# frozen_string_literal: true

module Accounting
  # Several expense categories, or several income categories, become one: "Rent
  # A", "Rent B" and "Rent C" become "Rent", each branch's rent marked with its
  # branch. One transaction — all of it moves or nothing changes.
  #
  #   Accounting::MergeCategories.new(
  #     target: rent, sources: [rent_a, rent_b], by: user,
  #     branches: { rent_a.id => a.id, rent.id => c.id }, name: "Rent"
  #   ).call
  #
  # `branches` is given only to a category's records that have no branch; one
  # already set is never changed. No amount, date or treasury changes: the
  # ledger lines are re-pointed where they are, not posted again.
  #
  # It cannot be undone, so the audit log keeps the ids that came from each
  # category and the ones that were given a branch.
  class MergeCategories
    class Error < StandardError; end

    # Costs of an import shipment look this one up by name and would create it
    # again.
    LOOKED_UP_BY_NAME = [::Inventory::RecordShipmentCostService::LANDED_CATEGORY].freeze

    attr_reader :target, :sources

    def initialize(target:, sources:, by:, branches: {}, name: nil)
      @target = target
      @sources = Array(sources).uniq
      @by = by
      @branches = branches.to_h.compact_blank
      @name = name.to_s.strip.presence || target&.name
    end

    # Returns how many expenses, incomes and vouchers changed category.
    def call
      ActiveRecord::Base.transaction do
        # Always the same order, so two merges cannot wait on each other.
        [target, *sources].compact.sort_by(&:id).each(&:lock!)
        reason = refusal
        raise Error, reason if reason

        # Every branch is set before anything moves: afterwards the target's own
        # records can no longer be told from the ones that joined it.
        given = [target, *sources].to_h { |category| [category.id, give_branch(category)] }
        old_names = sources.map(&:name)
        retitle_own_entries
        moved = sources.to_h { |category| [category.name, move(category)] }
        sources.each { |category| delete!(category) }
        rename_target
        write_audit(old_names, moved, given)
        moved.values.sum { |ids| ids.values.sum(&:size) }
      end
    rescue ActiveRecord::InvalidForeignKey
      # Something was recorded in a source between the move and the delete.
      raise Error, text(:changed)
    end

    # Why these cannot be merged, in words, or nil when they can.
    def refusal
      all = [target, *sources]
      return text(:choose_two) if target.nil? || sources.empty? || sources.include?(target)
      return text(:mixed) if all.map(&:class).uniq.size > 1 || all.map(&:company_id).uniq.size > 1
      return text(:system) if all.any?(&:system_managed?)
      return text(:automatic, name: automatic.name) if automatic
      return text(:drawer_shortage) if drawer_shortage_mixed?
      return text(:shared_account, name: target.name) if !side.expense? && shared_account?(target)
      return text(:name_taken, name: @name) if name_taken?

      text(:branch) if (@branches.values - Location.unscoped.where(company_id: target.company_id).pluck(:id)).any?
    end

    private

    def text(key, **) = I18n.t("accounting.category_pages.merge.refused.#{key}", **)
    def side = @side ||= CategorySide.of(target.class)
    def automatic = sources.find { |category| LOOKED_UP_BY_NAME.include?(category.name) }

    # Cashiers are not offered the drawer-shortage category for a paid-out, so
    # joining it with an ordinary one would hide that one from the till.
    def drawer_shortage_mixed?
      return false unless side.expense?

      ids = [target, *sources].map(&:id)
      used = Location.unscoped.where(cash_short_expense_category_id: ids).distinct.count(:cash_short_expense_category_id)
      used.positive? && used < ids.size
    end

    # The first income category has the code of the app's own sales account:
    # whatever joined it would read as sales in the ledger reports.
    def shared_account?(category) = SystemAccount::REGISTRY.key?(category.account_code)

    def name_taken?
      side.category_class.unscoped.where(company_id: target.company_id, name: @name)
          .where.not(id: [target, *sources].map(&:id)).exists?
    end

    def records(category) = side.record_class.unscoped.where(side.category_key => category.id)
    def vouchers(category) = Voucher.unscoped.where(side.category_key => category.id)

    # The automatic entries of those records.
    def entries_for(record_type, ids)
      JournalEntry.unscoped.where(company_id: target.company_id, source_record_type: record_type, source_record_id: ids)
    end

    # The branch goes on the record and on its entry: branch reports read the entry.
    def give_branch(category)
      branch = @branches[category.id]
      return {} if branch.blank?

      [records(category), vouchers(category)].to_h do |rows|
        ids = rows.where(location_id: nil).pluck(:id)
        rows.klass.unscoped.where(id: ids).update_all(location_id: branch)
        entries_for(rows.klass.name, ids).update_all(location_id: branch)
        [rows.klass.name, ids]
      end
    end

    def move(category)
      lines = ledger_lines(category).pluck(:id)
      ids = { side.record_class.name => records(category).pluck(:id), "Voucher" => vouchers(category).pluck(:id) }

      JournalEntryLine.where(id: lines).update_all(account_code: target.account_code, account_name: @name)
      retitle_entries(entries_for(side.record_class.name, ids[side.record_class.name]), category.name)
      records(category).update_all(side.category_key => target.id)
      vouchers(category).update_all(side.category_key => target.id)
      move_settings(category)
      ids
    end

    # The lines posted to this category. A code the app also uses for itself
    # belongs to it only on a record, a voucher or a manual entry naming it.
    def ledger_lines(category)
      lines = JournalEntryLine.joins(:journal_entry)
        .where(journal_entries: { company_id: category.company_id }, account_code: category.account_code)
      return lines unless shared_account?(category)

      lines.where(journal_entries: { source_record_type: [side.record_class.name, "Voucher"] })
           .or(lines.where(journal_entries: { source_record_type: nil }, account_name: category.name))
    end

    # "Expense — Rent A" becomes "Expense — Rent".
    def retitle_entries(entries, old_name)
      entries.where("RIGHT(description, LENGTH(:old)) = :old", old: old_name).update_all([
        "description = LEFT(description, LENGTH(description) - LENGTH(?)) || ?", old_name, @name
      ])
    end

    def move_settings(category)
      unless side.expense?
        Location.unscoped.where(cash_over_income_category_id: category.id).update_all(cash_over_income_category_id: target.id)
        return
      end

      Location.unscoped.where(cash_short_expense_category_id: category.id).update_all(cash_short_expense_category_id: target.id)
      Ingredient.unscoped.where(expense_category_id: category.id).update_all(expense_category_id: target.id)
      join_budgets(category)
    end

    # One budget per month: two for the same month add up.
    def join_budgets(category)
      Budget.unscoped.where(expense_category_id: category.id).find_each do |budget|
        twin = Budget.unscoped.find_by(expense_category_id: target.id, year: budget.year, month: budget.month)
        if twin
          twin.update!(amount_cents: twin.amount_cents + budget.amount_cents)
          budget.destroy!
        else
          budget.update_columns(expense_category_id: target.id)
        end
      end
    end

    # The category's own delete guard still stands: anything missed stops it
    # here and the whole merge rolls back.
    def delete!(category)
      raise Error, text(:changed) unless side.category_class.unscoped.find(category.id).destroy
    end

    # After the sources are gone, so the name can be one of theirs.
    def rename_target
      return if @name == target.name

      target.update!(name: @name)
      ledger_lines(target).then { |lines| JournalEntryLine.where(id: lines.pluck(:id)).update_all(account_name: @name) }
    end

    # Before anything joins the target, so no title is replaced twice.
    def retitle_own_entries
      retitle_entries(entries_for(side.record_class.name, records(target).pluck(:id)), target.name)
    end

    def write_audit(old_names, moved, given)
      AuditLogEntry.record!(
        action: "#{target.class.name.underscore}.merge", record: target, user: @by,
        changes_snapshot: { "merged_categories" => old_names.join("، "), "merged_records" => moved, "given_branch" => given }
      )
    end
  end
end
