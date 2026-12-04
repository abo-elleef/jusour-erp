# frozen_string_literal: true

module Accounting
  # Paid-outs (مصروف من الدرج): cash a cashier pays out of their drawer during a
  # shift — rent while the accountant is away, a repair, a delivery. Each is an
  # ordinary Expense in the category the user picks, paid from the drawer's own
  # treasury and linked to the drawer through cash_drawer_session_id.
  #
  # The drawer's expected cash is lower by every paid-out, so the cash that
  # really left is not read as a shortage. How the money moves:
  #
  #   the expense's payment voucher   drawer → paid out          (rent)
  #   the reconcile entry             sales clearing → drawer    (all cash taken,
  #                                                               paid-outs included)
  #   the deposit                     drawer → safe              (expected: lower by rent)
  #
  # so the drawer still ends at zero and the safe at what was counted.
  #
  # Adding, changing or removing one goes through here and nowhere else, so the
  # drawer is always re-synced: an open drawer recomputes its expected cash; a
  # reconciled one moves its stored expected by the change and is reconciled
  # again on the same count, which re-syncs the variance and its documents
  # (voucher to the cashier, waived expense, or over income).
  class DrawerPaidOuts
    Result = Struct.new(:success?, :expense, :error, keyword_init: true)

    EDITABLE_ATTRIBUTES = %i[expense_category_id amount_pounds description].freeze

    # What a paid-out can be booked to: any manual category except the branches'
    # "cash short" ones — booking there would make it a shortage again.
    def self.categories
      ExpenseCategory.manual
                     .where.not(id: Location.where.not(cash_short_expense_category_id: nil)
                                            .select(:cash_short_expense_category_id))
                     .ordered
    end

    def self.create(session:, by:, attributes:)
      new(session: session, by: by).create(attributes)
    end

    def self.update(expense:, by:, attributes:)
      new(session: expense.cash_drawer_session, by: by).update(expense, attributes)
    end

    def self.destroy(expense:, by:)
      new(session: expense.cash_drawer_session, by: by).destroy(expense)
    end

    def initialize(session:, by:)
      @session = session
      @by = by
    end

    def create(attributes)
      expense = @session.paid_out_expenses.build(
        company: @session.company,
        treasury: @session.treasury,
        location: @session.location,
        user: @by,
        expense_date: @session.session_date,
        recurrence: "one_time",
        is_auto_generated: false
      )
      expense.assign_attributes(attributes.to_h.symbolize_keys.slice(*EDITABLE_ATTRIBUTES))
      change(expense, :added) { expense.save }
    end

    def update(expense, attributes)
      expense.assign_attributes(attributes.to_h.symbolize_keys.slice(*EDITABLE_ATTRIBUTES))
      change(expense, :changed) { expense.save }
    end

    def destroy(expense)
      expense.amount_cents = 0
      change(expense, :removed) { expense.reload.destroy! }
    end

    private

    # `delta` is how much more cash left the drawer than before the change.
    def change(expense, kind)
      return failure(expense, :drawer_closed) unless editable_drawer?

      delta = expense.amount_cents.to_i - expense.amount_cents_was.to_i
      return failure(expense, :payroll_finalized) if payroll_blocks?(delta)

      return failure(expense, :invalid) unless allowed_category?(expense)

      saved = false
      CashDrawerSession.transaction do
        saved = yield
        raise ActiveRecord::Rollback unless saved

        resync_drawer!(delta)
        AuditLogEntry.record!(
          action: "cash_drawer.paid_out_#{kind}", record: @session, user: @by,
          changes_snapshot: {
            expense_id: expense.id,
            amount_cents: kind == :removed ? expense.amount_cents_was : expense.amount_cents,
            delta_cents: delta
          }
        )
      end
      return failure(expense, :invalid) unless saved

      Result.new(success?: true, expense: expense)
    end

    def allowed_category?(expense)
      return true if expense.expense_category_id.blank? # left to the model's own validation
      return true unless expense.new_record? || expense.expense_category_id_changed?
      return true if self.class.categories.exists?(id: expense.expense_category_id)

      expense.errors.add(:expense_category, :invalid)
      false
    end

    def editable_drawer?
      @session.open? || @session.status == "reconciled"
    end

    def resync_drawer!(delta)
      service = CashReconciliationService.new(@session)
      if @session.open?
        service.compute_expected!
      else
        # Only the paid-out moves: recomputing everything here would also pick up
        # whatever else changed since the close.
        @session.update!(expected_cash_cents: @session.expected_cash_cents.to_i - delta)
        service.reconcile!(@session.counted_cash_cents, by: @by)
      end
    end

    # The bearer's payroll for the month already netted this drawer's shortage
    # voucher (or its absence). A paid-out that would change that voucher is
    # refused, the same as a waiver is.
    def payroll_blocks?(delta)
      return false unless @session.status == "reconciled"
      return false unless @session.variance_documented? && !@session.shortage_waived?

      before = voucher_cents(@session.variance_cents.to_i)
      after = voucher_cents(@session.variance_cents.to_i + delta)
      before != after && @session.shortage_payroll_finalized?
    end

    def voucher_cents(variance) = variance.negative? ? -variance : 0

    def failure(expense, error)
      Result.new(success?: false, expense: expense, error: error)
    end
  end
end
