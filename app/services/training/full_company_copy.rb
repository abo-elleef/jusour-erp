# frozen_string_literal: true

module Training
  # Copies EVERYTHING one company owns into a brand-new company: setup, people,
  # customers, leads, invoices, credit notes, vouchers, journal entries, stock and
  # balances. Staff can then train on their own real data without touching it.
  #
  # Unlike Training::CompanyCopy (catalogue only, fresh logins), this keeps the
  # real staff list: each user's email keeps its name part and moves to
  # EMAIL_DOMAIN (emara@bazzardenteg.com -> emara@bazzar.training), and every
  # user gets one shared training password.
  #
  # HOW: plain SQL, no models and no callbacks. Every row the source owns is
  # found (tables with company_id, then child rows that point at those, until
  # nothing new turns up) and given a fresh uuid. Rows are then re-inserted with
  # every uuid that pointed at a source row rewritten to point at its copy —
  # foreign keys, polymorphic *_id columns, uuid arrays and uuids inside jsonb.
  #
  # SAFETY: the source is only ever SELECTed from. Every write is an INSERT of a
  # new row, or an UPDATE restricted to new ids. It all runs in one transaction,
  # and a final check aborts it if any copied row still points at a source row.
  #
  # NOT COPIED, on purpose:
  # - accounting_integrations: they hold the source's real credentials.
  # - file attachments (payment proofs, waybills, images): the copy would share
  #   the source's stored files, so purging the training company later would
  #   delete the source's files too.
  # - notifications, model audits, print and receipt logs, public-menu visits.
  # - the storefront's subdomain and custom domain (the copy would take over the
  #   source's public site); the copied storefront starts disabled.
  # - live tokens (payroll links, print agent, receipt/shipment tokens) are
  #   replaced, so no source link opens the copy and vice versa.
  #
  #   Training::FullCompanyCopy.call(source_slug: "bazzar", slug: "bazzar-training",
  #                                  email_domain: "bazzar.training")
  class FullCompanyCopy
    SKIP_TABLES = %w[
      schema_migrations ar_internal_metadata companies super_admin_users
      accounting_integrations notifications audits
      active_storage_attachments active_storage_blobs active_storage_variant_records
      print_logs receipt_logs menu_visits
    ].freeze

    # Random replacement for a token column that is unique across all companies.
    RANDOM_TOKEN = "md5(random()::text || clock_timestamp()::text)"

    # Per-table column overrides (SQL expressions over the source row `t`).
    # Applied after uuid remapping, so they win.
    def overrides
      @overrides ||= {
        "users" => {
          "email" => "lower(split_part(t.email, '@', 1)) || '@' || #{quote(@email_domain)}",
          "encrypted_password" => quote(@password_digest),
          "reset_password_token" => "NULL",
          "reset_password_sent_at" => "NULL",
          "remember_created_at" => "NULL",
          "payroll_access_token" => "CASE WHEN t.payroll_access_token IS NULL THEN NULL ELSE #{RANDOM_TOKEN} END",
          "payroll_pin_failed_attempts" => "0",
          "payroll_pin_locked_until" => "NULL"
        },
        "company_settings" => {
          "print_agent_token" => "NULL",
          "restaurant_name" => quote(@name)
        },
        "storefronts" => {
          "enabled" => "false",
          "subdomain" => "NULL",
          "custom_domain" => "NULL"
        },
        "orders" => { "receipt_token" => "CASE WHEN t.receipt_token IS NULL THEN NULL ELSE #{RANDOM_TOKEN} END" },
        "online_order_requests" => { "token" => "CASE WHEN t.token IS NULL THEN NULL ELSE #{RANDOM_TOKEN} END" },
        "stock_transfer_shipments" => { "send_token" => "CASE WHEN t.send_token IS NULL THEN NULL ELSE #{RANDOM_TOKEN} END" }
      }
    end

    UUID_PATTERN = /\h{8}-\h{4}-\h{4}-\h{4}-\h{12}/

    Result = Struct.new(:company, :password, :emails, :counts, keyword_init: true)

    def self.call(**kwargs)
      new(**kwargs).call
    end

    def initialize(source_slug:, slug:, email_domain: nil, name: nil, password: nil)
      @source_slug = source_slug.to_s.strip
      @slug = slug.to_s.strip
      @email_domain = (email_domain.presence || "#{@slug}.training").to_s.strip.downcase.delete_prefix("@")
      @name = name.presence
      @password = password.presence || "Train-#{SecureRandom.alphanumeric(8)}"
      @counts = {}
    end

    def call
      validate!
      @name ||= "#{@source.name} — Training"
      @password_digest = User.new(password: @password).encrypted_password

      conn.transaction do
        conn.execute("SET LOCAL statement_timeout = 0")
        create_map!
        insert_company!
        collect_rows!
        collect_skipped_ids!
        tables_in_insert_order.each { |table| copy_table!(table) }
        remap_jsonb!
        verify!
      end

      Result.new(
        company: Company.unscoped.find(@new_company_id),
        password: @password,
        emails: User.unscoped.where(company_id: @new_company_id).order(:email).pluck(:email),
        counts: @counts
      )
    end

    private

    def conn
      ActiveRecord::Base.connection
    end

    def quote(value)
      conn.quote(value)
    end

    def validate!
      raise ArgumentError, "SOURCE_SLUG is required" if @source_slug.blank?
      raise ArgumentError, "SLUG is required" if @slug.blank?
      raise ArgumentError, "SLUG must match [a-z0-9-]+" unless @slug.match?(/\A[a-z0-9\-]+\z/)
      raise ArgumentError, "SLUG must differ from SOURCE_SLUG" if @slug == @source_slug
      raise ArgumentError, "EMAIL_DOMAIN looks wrong: #{@email_domain}" unless @email_domain.match?(/\A[a-z0-9.\-]+\.[a-z]+\z/)
      raise ArgumentError, "Company slug=#{@slug} already exists. Pick another SLUG." if Company.unscoped.exists?(slug: @slug)
      raise ArgumentError, "PASSWORD must be at least 8 characters" if @password.length < 8

      @source = Company.unscoped.find_by(slug: @source_slug)
      raise ArgumentError, "No company with slug=#{@source_slug}" if @source.nil?

      source_domain = User.unscoped.where(company_id: @source.id)
                          .pluck(:email).map { |e| e.split("@", 2).last.to_s.downcase }.uniq
      if source_domain.include?(@email_domain)
        raise ArgumentError, "EMAIL_DOMAIN #{@email_domain} is the source's own domain"
      end

      new_emails = User.unscoped.where(company_id: @source.id).pluck(:email)
                       .map { |e| "#{e.split('@', 2).first.downcase}@#{@email_domain}" }
      dupes = new_emails.tally.select { |_, n| n > 1 }.keys
      raise ArgumentError, "Two users would share an email: #{dupes.join(', ')}" if dupes.any?

      taken = User.unscoped.where("lower(email) IN (?)", new_emails).pluck(:email)
      raise ArgumentError, "Emails already in use: #{taken.join(', ')}" if taken.any?
    end

    # ------------------------------------------------------------ schema facts

    def columns(table)
      @columns ||= {}
      @columns[table] ||= conn.select_rows(<<~SQL)
        SELECT column_name, udt_name FROM information_schema.columns
        WHERE table_schema = 'public' AND table_name = #{quote(table)} AND is_generated = 'NEVER'
        ORDER BY ordinal_position
      SQL
    end

    def all_tables
      @all_tables ||= conn.select_values(<<~SQL) - SKIP_TABLES
        SELECT table_name FROM information_schema.tables
        WHERE table_schema = 'public' AND table_type = 'BASE TABLE' ORDER BY table_name
      SQL
    end

    def tenant_table?(table)
      columns(table).any? { |name, _| name == "company_id" }
    end

    def uuid_columns(table)
      columns(table).select { |name, type| type == "uuid" && name != "id" }.map(&:first)
    end

    def has_uuid_id?(table)
      columns(table).any? { |name, type| name == "id" && type == "uuid" }
    end

    # ------------------------------------------------------------ collection

    def create_map!
      conn.execute(<<~SQL)
        CREATE TEMP TABLE _copy_map (tbl text NOT NULL, old_id uuid PRIMARY KEY, new_id uuid NOT NULL UNIQUE)
        ON COMMIT DROP
      SQL
      conn.execute("CREATE TEMP TABLE _copy_skip (old_id uuid PRIMARY KEY) ON COMMIT DROP")
    end

    def insert_company!
      @new_company_id = SecureRandom.uuid
      conn.execute(<<~SQL)
        INSERT INTO _copy_map (tbl, old_id, new_id) VALUES ('companies', #{quote(@source.id)}, #{quote(@new_company_id)})
      SQL
      cols = columns("companies").map(&:first)
      exprs = cols.map do |col|
        case col
        when "id" then quote(@new_company_id)
        when "name" then quote(@name)
        when "slug" then quote(@slug)
        when "active" then "true"
        when "menu_domain" then "NULL"
        when "created_at", "updated_at" then "now()"
        else "t.#{conn.quote_column_name(col)}"
        end
      end
      conn.execute(<<~SQL)
        INSERT INTO companies (#{cols.map { |c| conn.quote_column_name(c) }.join(', ')})
        SELECT #{exprs.join(', ')} FROM companies t WHERE t.id = #{quote(@source.id)}
      SQL
      @counts["companies"] = 1
    end

    # Every row with the source's company_id, then every child row (no
    # company_id of its own) that points at an already-collected row, repeated
    # until a full pass finds nothing new.
    def collect_rows!
      all_tables.select { |t| tenant_table?(t) && has_uuid_id?(t) }.each do |table|
        conn.execute(<<~SQL)
          INSERT INTO _copy_map (tbl, old_id, new_id)
          SELECT #{quote(table)}, t.id, gen_random_uuid() FROM #{conn.quote_table_name(table)} t
          WHERE t.company_id = #{quote(@source.id)}
        SQL
      end

      children = all_tables.reject { |t| tenant_table?(t) }.select { |t| has_uuid_id?(t) && uuid_columns(t).any? }
      loop do
        added = 0
        children.each do |table|
          condition = uuid_columns(table).map { |c| "t.#{conn.quote_column_name(c)} IN (SELECT old_id FROM _copy_map)" }.join(" OR ")
          added += conn.exec_update(<<~SQL)
            INSERT INTO _copy_map (tbl, old_id, new_id)
            SELECT #{quote(table)}, t.id, gen_random_uuid() FROM #{conn.quote_table_name(table)} t
            WHERE (#{condition}) AND NOT EXISTS (SELECT 1 FROM _copy_map m WHERE m.old_id = t.id)
          SQL
        end
        break if added.zero?
      end
    end

    # Source-owned rows we deliberately leave behind. A copied row that points at
    # one gets NULL there instead of a reference into the source company.
    def collect_skipped_ids!
      (SKIP_TABLES & tenant_tables_in_db).each do |table|
        # Only uuid rows can be pointed at by a copied row (audits have bigint ids).
        next unless has_uuid_id?(table)

        conn.execute(<<~SQL)
          INSERT INTO _copy_skip (old_id)
          SELECT t.id FROM #{conn.quote_table_name(table)} t WHERE t.company_id = #{quote(@source.id)}
          ON CONFLICT DO NOTHING
        SQL
      end
      %w[active_storage_attachments print_logs receipt_logs].each do |table|
        next unless conn.table_exists?(table)

        cond = uuid_columns(table).map { |c| "t.#{conn.quote_column_name(c)} IN (SELECT old_id FROM _copy_map)" }
        next if cond.empty?

        conn.execute(<<~SQL)
          INSERT INTO _copy_skip (old_id)
          SELECT t.id FROM #{conn.quote_table_name(table)} t WHERE #{cond.join(' OR ')}
          ON CONFLICT DO NOTHING
        SQL
      end
    end

    def tenant_tables_in_db
      conn.select_values(<<~SQL)
        SELECT table_name FROM information_schema.columns
        WHERE table_schema = 'public' AND column_name = 'company_id' AND table_name <> 'companies'
      SQL
    end

    # Parents before children, by the real foreign keys. Self-references are
    # fine: one INSERT ... SELECT per table, and Postgres checks a non-deferred
    # foreign key at the end of the statement.
    def tables_in_insert_order
      tables = conn.select_values("SELECT DISTINCT tbl FROM _copy_map WHERE tbl <> 'companies'")
      edges = conn.select_rows(<<~SQL)
        SELECT DISTINCT child.relname, parent.relname
        FROM pg_constraint c
        JOIN pg_class child ON child.oid = c.conrelid
        JOIN pg_class parent ON parent.oid = c.confrelid
        WHERE c.contype = 'f' AND child.relname <> parent.relname
      SQL
      deps = tables.index_with { [] }
      edges.each { |child, parent| deps[child] << parent if deps.key?(child) && deps.key?(parent) }

      ordered = []
      until deps.empty?
        ready = deps.select { |_, parents| (parents - ordered).empty? }.keys.sort
        raise "Foreign-key cycle between: #{deps.keys.sort.join(', ')}" if ready.empty?

        ordered.concat(ready)
        ready.each { |t| deps.delete(t) }
      end
      ordered
    end

    # ------------------------------------------------------------ copying

    def remap(expr)
      "COALESCE((SELECT m.new_id FROM _copy_map m WHERE m.old_id = #{expr}), " \
        "CASE WHEN #{expr} IN (SELECT old_id FROM _copy_skip) THEN NULL ELSE #{expr} END)"
    end

    def remap_array(expr)
      "CASE WHEN #{expr} IS NULL THEN NULL ELSE ARRAY(SELECT COALESCE(m.new_id, u.x) FROM unnest(#{expr}) " \
        "WITH ORDINALITY u(x, n) LEFT JOIN _copy_map m ON m.old_id = u.x ORDER BY u.n)::uuid[] END"
    end

    def copy_table!(table)
      table_overrides = overrides.fetch(table, {})
      cols = columns(table)
      exprs = cols.map do |name, type|
        ref = "t.#{conn.quote_column_name(name)}"
        if name == "id" then "cm.new_id"
        elsif table_overrides.key?(name) then table_overrides[name]
        elsif type == "uuid" then remap(ref)
        elsif type == "_uuid" then remap_array(ref)
        else ref
        end
      end
      @counts[table] = conn.exec_update(<<~SQL)
        INSERT INTO #{conn.quote_table_name(table)} (#{cols.map { |c, _| conn.quote_column_name(c) }.join(', ')})
        SELECT #{exprs.join(', ')}
        FROM #{conn.quote_table_name(table)} t
        JOIN _copy_map cm ON cm.old_id = t.id AND cm.tbl = #{quote(table)}
      SQL
    end

    # uuids stored inside jsonb (notification params, ticket comment data, audit
    # snapshots…) are rewritten in Ruby: there are few such rows.
    def remap_jsonb!
      map = conn.select_rows("SELECT old_id, new_id FROM _copy_map").to_h
      conn.select_values("SELECT DISTINCT tbl FROM _copy_map WHERE tbl <> 'companies'").each do |table|
        columns(table).select { |_, type| %w[jsonb json].include?(type) }.each do |col, type|
          qcol = conn.quote_column_name(col)
          rows = conn.select_rows(<<~SQL)
            SELECT t.id, t.#{qcol}::text FROM #{conn.quote_table_name(table)} t
            JOIN _copy_map cm ON cm.new_id = t.id
            WHERE t.#{qcol}::text ~ '[0-9a-f]{8}-[0-9a-f]{4}-'
          SQL
          rows.each do |id, text|
            fixed = text.gsub(UUID_PATTERN) { |uuid| map.fetch(uuid, uuid) }
            next if fixed == text

            conn.execute(<<~SQL)
              UPDATE #{conn.quote_table_name(table)} SET #{qcol} = #{quote(fixed)}::#{type} WHERE id = #{quote(id)}
            SQL
          end
        end
      end
    end

    # Abort the whole copy if any copied row still points at a source row.
    def verify!
      leaks = []
      conn.select_values("SELECT DISTINCT tbl FROM _copy_map WHERE tbl <> 'companies'").each do |table|
        uuid_columns(table).each do |col|
          qcol = conn.quote_column_name(col)
          n = conn.select_value(<<~SQL).to_i
            SELECT count(*) FROM #{conn.quote_table_name(table)} t
            JOIN _copy_map cm ON cm.new_id = t.id
            WHERE t.#{qcol} IN (SELECT old_id FROM _copy_map UNION ALL SELECT old_id FROM _copy_skip)
          SQL
          leaks << "#{table}.#{col} (#{n})" if n.positive?
        end
      end
      raise "Copy still points at #{@source_slug} rows: #{leaks.join(', ')} — rolled back" if leaks.any?
    end
  end
end
