# frozen_string_literal: true

module Sales
  # How the distributor's client base moves month by month: who bought for the
  # first time, who kept buying, who came back after a break, and who stopped.
  #
  # A client is "new" in the month of their FIRST realized invoice (confirmed or
  # historical), never by Customer#created_at: customer records were bulk
  # imported, so their creation date says nothing about when they started buying.
  #
  # Every month a client bought in is exactly one of:
  #   new        — their first purchase month ever;
  #   returning  — bought before, and within the last LOST_AFTER_MONTHS months;
  #   won back   — bought before, but not for LOST_AFTER_MONTHS months or more.
  # So active = new + returning + won back, always.
  #
  # A client is "lost" in the month their LOST_AFTER_MONTHS-th empty month ends
  # (bought in January, nothing in Feb–Apr → lost in April). Buying again later
  # counts them as won back.
  #
  # Sales are net: realized invoices less realized credit notes, both by their
  # document date's calendar month. A credit note in the client's first month
  # counts against new-client sales; any other month, against existing clients.
  #
  # History is always read in full (the date range only picks which months are
  # shown) — "new" and "won back" depend on what happened before the range.
  #
  # All grouping is done in SQL down to one row per client per month, then
  # classified in Ruby: that is (clients × months they bought in), small even
  # for years of invoices.
  #
  # source: :orders reads a restaurant's customers instead: completed POS orders
  # that carry a customer (the ones the Sales report counts), each on its
  # business_date, worth subtotal less discount (no delivery fee, no tax), less
  # payment refunds on those orders in the order's month. Same classification;
  # the At risk "lost" choices are days rather than months, because people
  # order food weekly.
  class CustomerInsightsService
    LOST_AFTER_MONTHS = 3
    COHORT_MONTHS = 12
    TOP_CUSTOMERS = 20
    # At risk: at least this many purchase days (so there is a usual gap to go
    # on) and quiet for more than AT_RISK_FACTOR × that usual gap.
    AT_RISK_MIN_PURCHASES = 3
    AT_RISK_FACTOR = 2
    # The At risk tab lets the reader pick both of its periods (see #at_risk);
    # these are the choices and the defaults. The monthly table always uses
    # LOST_AFTER_MONTHS.
    AT_RISK_LOST_AFTER_CHOICES = [1, 2, 3, 6].freeze
    AT_RISK_WITHIN_CHOICES = [3, 6, 12, 24].freeze
    AT_RISK_WITHIN_MONTHS = 6
    # Restaurants (source: :orders): lost after 2 weeks / 1 / 2 / 3 months of
    # no orders; last ordered within 1 / 3 / 6 months.
    ORDERS_LOST_AFTER_DAYS = [14, 30, 60, 90].freeze
    ORDERS_LOST_AFTER_DEFAULT = 30
    ORDERS_WITHIN_CHOICES = [1, 3, 6].freeze
    ORDERS_WITHIN_DEFAULT = 3
    SOURCES = %i[invoices orders].freeze
    UNASSIGNED = "none"
    KINDS = %w[new returning won_back lost].freeze

    MonthRow = Struct.new(:month, :active, :new_count, :returning, :won_back, :lost,
                          :new_sales_cents, :existing_sales_cents, :invoice_count, :invoiced_cents,
                          keyword_init: true) do
      def sales_cents = new_sales_cents + existing_sales_cents
      def average_invoice_cents = invoice_count.positive? ? invoiced_cents / invoice_count : 0
    end

    CohortRow = Struct.new(:month, :size, :active_counts, keyword_init: true) do
      def pct(offset) = size.positive? ? (active_counts[offset] * 100.0 / size) : 0
    end

    CustomerRow = Struct.new(:customer, :first_invoice_date, :last_invoice_date, :invoice_count,
                             :lifetime_cents, :period_cents, :days_quiet, :usual_gap_days, :share_pct,
                             :cumulative_pct, :lost, :last_invoice_id, keyword_init: true)

    GroupRow = Struct.new(:key, :name, :count, :sales_cents, keyword_init: true)

    # start_month / end_month: any date inside the first and last month shown.
    # `ownership:` (a Sales::OwnershipScope) narrows the client base to the
    # clients that user owns; nil = every client of the company.
    # `rep:` narrows it further to one salesperson's assigned clients (a user
    # id), or to clients with nobody assigned (UNASSIGNED).
    # `source:` :invoices (distribution, the default) or :orders (restaurants);
    # `order_type:` narrows :orders to delivery, pickup or table orders.
    def initialize(start_month, end_month, customer_type: nil, ownership: nil, rep: nil, today: Date.current,
                   source: :invoices, order_type: nil)
      @start_month = start_month.beginning_of_month
      @end_month = end_month.beginning_of_month
      @source = SOURCES.include?(source) ? source : :invoices
      @order_type = order_type if orders? && Order::ORDER_TYPES.include?(order_type)
      @customer_type = customer_type if Customer::CUSTOMER_TYPES.include?(customer_type)
      @ownership = ownership
      @rep = rep
      @today = today
    end

    attr_reader :start_month, :end_month

    def orders? = @source == :orders

    # The At risk period choices and defaults for this source.
    def lost_after_choices = orders? ? ORDERS_LOST_AFTER_DAYS : AT_RISK_LOST_AFTER_CHOICES
    def within_choices = orders? ? ORDERS_WITHIN_CHOICES : AT_RISK_WITHIN_CHOICES
    def default_lost_after = orders? ? ORDERS_LOST_AFTER_DEFAULT : LOST_AFTER_MONTHS
    def default_within = orders? ? ORDERS_WITHIN_DEFAULT : AT_RISK_WITHIN_MONTHS

    def months
      @months ||= begin
        list = []
        m = @start_month
        while m <= @end_month
          list << m
          m = m.next_month
        end
        list
      end
    end

    # The month still running: its "lost" and sales figures are not final.
    def current_month = @today.beginning_of_month

    # One row per month in the range, oldest first.
    def monthly
      classify
      months.map { |m| @month_rows[m] }
    end

    # Totals across the range for the summable columns.
    def monthly_totals
      rows = monthly
      {
        new_count: rows.sum(&:new_count), won_back: rows.sum(&:won_back), lost: rows.sum(&:lost),
        new_sales_cents: rows.sum(&:new_sales_cents), existing_sales_cents: rows.sum(&:existing_sales_cents),
        invoice_count: rows.sum(&:invoice_count), invoiced_cents: rows.sum(&:invoiced_cents),
        # A client active in several months is one client.
        active: activity.count { |_, by_month| by_month.keys.any? { |m| in_range?(m) } }
      }
    end

    # The clients behind one number of the monthly table.
    def members(kind, month)
      return [] unless KINDS.include?(kind)

      classify
      ids = @members[[kind, month.beginning_of_month]]
      period_cents = ids.to_h { |id| [id, sales_in(id, [month.beginning_of_month])] }
      customer_rows(ids, period_cents: period_cents).sort_by { |r| -r.period_cents }
    end

    # Clients grouped by the month of their first purchase (only months in the
    # range), with how many of them bought again 0..COHORT_MONTHS-1 months later.
    def cohorts
      by_first = Hash.new { |h, k| h[k] = [] }
      activity.each do |id, by_month|
        first = by_month.keys.min
        by_first[first] << id if in_range?(first)
      end

      months.filter_map do |cohort|
        ids = by_first[cohort]
        next if ids.empty?

        span = [COHORT_MONTHS, month_diff(cohort, [@end_month, current_month].min) + 1].min
        counts = Array.new(span, 0)
        ids.each do |id|
          activity[id].each_key do |m|
            offset = month_diff(cohort, m)
            counts[offset] += 1 if offset >= 0 && offset < span
          end
        end
        CohortRow.new(month: cohort, size: ids.size, active_counts: counts)
      end
    end

    # As of today, not the range: clients who usually buy regularly but are
    # overdue by more than AT_RISK_FACTOR × their usual gap, whose last purchase
    # is within the last `within` months. row.lost: `lost_after` months or more
    # without buying (same month counting as the monthly table) — for :orders,
    # `lost_after` days or more since the last order. Most valuable first.
    # Unknown period choices fall back to the defaults.
    def at_risk(lost_after: default_lost_after, within: default_within)
      lost_after = default_lost_after unless lost_after_choices.include?(lost_after)
      within = default_within unless within_choices.include?(within)

      # A list to work from, so no deleted clients; the monthly figures keep them.
      dates = documents.where(customer_id: population.kept.select(:id))
        .distinct.pluck(:customer_id, Arel.sql(document_date))
        .group_by(&:first).transform_values { |pairs| pairs.map(&:last).sort }

      flagged = dates.filter_map do |id, days|
        next if days.size < AT_RISK_MIN_PURCHASES
        next if days.last < @today.advance(months: -within)

        usual = median(days.each_cons(2).map { |a, b| (b - a).to_i })
        quiet = (@today - days.last).to_i
        next unless usual.positive? && quiet > usual * AT_RISK_FACTOR

        lost = if orders? then quiet >= lost_after
               else month_diff(days.last.beginning_of_month, current_month) >= lost_after
               end
        [id, { days_quiet: quiet, usual_gap_days: usual, lost: lost }]
      end

      extra = flagged.to_h
      customer_rows(extra.keys, extra: extra).sort_by { |r| -r.lifetime_cents }
    end

    # How much of the range's net sales the biggest clients account for.
    def concentration
      totals = activity.keys.to_h { |id| [id, sales_in(id, months)] }.select { |_, cents| cents.positive? }
      ranked = totals.sort_by { |_, cents| -cents }
      total = ranked.sum(&:last)
      top_fifth = (ranked.size / 5.0).ceil

      cumulative = 0
      top = ranked.first(TOP_CUSTOMERS).map do |id, cents|
        cumulative += cents
        [id, { period_cents: cents, share_pct: pct(cents, total), cumulative_pct: pct(cumulative, total) }]
      end.to_h

      {
        total_cents: total,
        customer_count: ranked.size,
        top_10_pct: pct(ranked.first(10).sum(&:last), total),
        top_fifth_count: top_fifth,
        top_fifth_pct: pct(ranked.first(top_fifth).sum(&:last), total),
        rows: customer_rows(top.keys, extra: top).sort_by { |r| -r.period_cents }
      }
    end

    # New clients in the range, grouped three ways, with their net sales in the
    # range. Rep = the client's current salesperson.
    def new_client_breakdowns
      classify
      ids = months.flat_map { |m| @members[["new", m]] }
      return order_breakdowns(ids) if orders?

      customers = Customer.where(id: ids).includes(:assigned_user, :originating_lead).to_a
      sales = ids.to_h { |id| [id, sales_in(id, months)] }

      {
        by_rep: group_rows(customers, sales) { |c| [c.assigned_user_id, c.assigned_user&.name] },
        by_type: group_rows(customers, sales) { |c| [c.customer_type, c.customer_type] },
        by_source: group_rows(customers, sales) { |c| [c.originating_lead&.source, c.originating_lead&.source] }
      }
    end

    private

    # Restaurants: new customers by the type and branch of their first order.
    def order_breakdowns(ids)
      firsts = documents.where(customer_id: ids)
        .order(:customer_id, :business_date, :created_at)
        .pluck(Arel.sql("DISTINCT ON (orders.customer_id) orders.customer_id"), :order_type, :location_id)
      branches = Location.where(id: firsts.map(&:last).compact.uniq).pluck(:id, :name).to_h
      sales = ids.to_h { |id| [id, sales_in(id, months)] }
      group = lambda do |pick|
        firsts.group_by(&pick).map do |(key, name), rows|
          GroupRow.new(key: key, name: name, count: rows.size, sales_cents: rows.sum { |r| sales[r.first] })
        end.sort_by { |r| [-r.count, -r.sales_cents] }
      end

      {
        by_order_type: group.call(->(r) { [r[1], r[1]] }),
        by_branch: group.call(->(r) { [r[2], branches[r[2]]] })
      }
    end

    # The documents a purchase is read from: realized invoices, or for
    # restaurants completed orders with a customer (of one type, if picked).
    def documents
      return CustomerInvoice.realized unless orders?

      scope = Order.where(status: "completed").where.not(customer_id: nil)
      @order_type ? scope.where(order_type: @order_type) : scope
    end

    def document_date = orders? ? "orders.business_date" : "customer_invoices.invoice_date"

    def document_amount = orders? ? ::Accounting::RevenueCalculator::ORDER_NET_SALES : "customer_invoices.total_cents"

    # [customer_id, month, cents] given back: realized credit notes by their
    # date, or refunds on counted orders in the order's month.
    def credit_rows(customer_ids)
      if orders?
        month = Arel.sql("DATE_TRUNC('month', orders.business_date)::date")
        Payment.joins(:order).merge(documents.where(customer_id: customer_ids))
          .where(status: %w[refunded partially_refunded])
          .group("orders.customer_id", month)
          .pluck(Arel.sql("orders.customer_id"), month, Arel.sql("SUM(payments.refunded_amount_cents)"))
      else
        month = Arel.sql("DATE_TRUNC('month', credit_notes.credit_note_date)::date")
        CreditNote.realized.where(customer_id: customer_ids)
          .group(:customer_id, month)
          .pluck(:customer_id, month, Arel.sql("SUM(credit_notes.total_cents)"))
      end
    end

    # { customer_id => { month => { count:, invoiced: } } } over all history.
    def activity
      @activity ||= begin
        month = Arel.sql("DATE_TRUNC('month', #{document_date})::date")
        data = Hash.new { |h, k| h[k] = {} }
        documents.where(customer_id: population.select(:id))
          .group(:customer_id, month)
          .pluck(:customer_id, month, Arel.sql("COUNT(*)"), Arel.sql("SUM(#{document_amount})"))
          .each { |id, m, count, cents| data[id][m.to_date] = { count: count.to_i, invoiced: cents.to_i } }
        data.default_proc = nil # dig on a missing client must not add one
        data
      end
    end

    # { customer_id => { month => credited cents } } over all history.
    def credits
      @credits ||= begin
        data = Hash.new { |h, k| h[k] = {} }
        credit_rows(population.select(:id))
          .each { |id, m, cents| data[id][m.to_date] = cents.to_i }
        data.default = {}.freeze # also drops the default proc
        data
      end
    end

    def population
      relation = Customer.all
      relation = relation.where(customer_type: @customer_type) if @customer_type
      relation = relation.where(assigned_user_id: @rep == UNASSIGNED ? nil : @rep) if @rep.present?
      @ownership ? @ownership.customers(relation) : relation
    end

    def classify
      return if @month_rows

      @month_rows = months.to_h do |m|
        [m, MonthRow.new(month: m, active: 0, new_count: 0, returning: 0, won_back: 0, lost: 0,
                         new_sales_cents: 0, existing_sales_cents: 0, invoice_count: 0, invoiced_cents: 0)]
      end
      @members = Hash.new { |h, k| h[k] = [] }

      activity.each do |id, by_month|
        bought = by_month.keys.sort
        first = bought.first
        previous = nil

        bought.each do |m|
          kind = if previous.nil? then "new"
                 elsif month_diff(previous, m) > LOST_AFTER_MONTHS then "won_back"
                 else "returning"
                 end
          lost_at = previous && previous.advance(months: LOST_AFTER_MONTHS)
          tally_lost(id, lost_at) if kind == "won_back"
          tally(id, kind, m, by_month[m])
          previous = m
        end
        tally_lost(id, bought.last.advance(months: LOST_AFTER_MONTHS))

        (by_month.keys | credits[id].keys).each do |m|
          row = @month_rows[m] or next
          net = by_month.dig(m, :invoiced).to_i - credits[id][m].to_i
          m == first ? row.new_sales_cents += net : row.existing_sales_cents += net
        end
      end

      # Credit notes of clients who never had an invoice: existing-client sales.
      (credits.keys - activity.keys).each do |id|
        credits[id].each { |m, cents| (row = @month_rows[m]) && row.existing_sales_cents -= cents }
      end
    end

    def tally(id, kind, month, stats)
      row = @month_rows[month] or return

      row.active += 1
      row.invoice_count += stats[:count]
      row.invoiced_cents += stats[:invoiced]
      case kind
      when "new" then row.new_count += 1
      when "won_back" then row.won_back += 1
      else row.returning += 1
      end
      @members[[kind, month]] << id
    end

    def tally_lost(id, month)
      row = @month_rows[month] or return
      return if month > current_month

      row.lost += 1
      @members[["lost", month]] << id
    end

    def sales_in(id, months_list)
      months_list.sum { |m| activity.dig(id, m, :invoiced).to_i - credits.dig(id, m).to_i }
    end

    def in_range?(month) = month >= @start_month && month <= @end_month

    def month_diff(from, to) = (to.year * 12 + to.month) - (from.year * 12 + from.month)

    def median(values)
      return 0 if values.empty?

      sorted = values.sort
      mid = sorted.size / 2
      sorted.size.odd? ? sorted[mid] : (sorted[mid - 1] + sorted[mid]) / 2.0
    end

    def pct(part, whole) = whole.positive? ? (part * 100.0 / whole) : 0

    # Client rows with lifetime figures, for any list of client ids.
    def customer_rows(ids, period_cents: {}, extra: {})
      return [] if ids.empty?

      life = documents.where(customer_id: ids).group(:customer_id)
        .pluck(:customer_id, Arel.sql("MIN(#{document_date})"), Arel.sql("MAX(#{document_date})"),
               Arel.sql("COUNT(*)"), Arel.sql("SUM(#{document_amount})"))
        .to_h { |id, first, last, count, cents| [id, [first, last, count.to_i, cents.to_i]] }
      returned = credit_rows(ids).each_with_object(Hash.new(0)) { |(id, _, cents), h| h[id] += cents.to_i }
      # The document behind last_invoice_date (latest date, then latest made).
      table = documents.table_name
      last_ids = documents.where(customer_id: ids)
        .order(Arel.sql("#{table}.customer_id, #{document_date} DESC, #{table}.created_at DESC"))
        .pluck(Arel.sql("DISTINCT ON (#{table}.customer_id) #{table}.customer_id"), Arel.sql("#{table}.id"))
        .to_h

      Customer.where(id: ids).includes(:assigned_user).map do |customer|
        first, last, count, cents = life.fetch(customer.id, [nil, nil, 0, 0])
        CustomerRow.new(customer: customer, first_invoice_date: first, last_invoice_date: last,
                        invoice_count: count, lifetime_cents: cents - returned[customer.id].to_i,
                        period_cents: period_cents[customer.id], last_invoice_id: last_ids[customer.id],
                        **extra.fetch(customer.id, {}))
      end
    end

    def group_rows(customers, sales)
      customers.group_by { |c| yield(c) }.map do |(key, name), members|
        GroupRow.new(key: key, name: name, count: members.size, sales_cents: members.sum { |c| sales[c.id] })
      end.sort_by { |r| [-r.count, -r.sales_cents] }
    end
  end
end
