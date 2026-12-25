# frozen_string_literal: true

module Accounting
  # Bridges the two numbers owners most often think should match and don't:
  # the P&L's net profit and the cash flow statement's net change in cash.
  #
  # Profit answers "what did we earn", cash answers "what moved through the
  # safe". Every line below is a place where those two legitimately diverge —
  # money spent that is not an expense (stock, drawings, assets), or an expense
  # that has not been paid yet.
  #
  # Both ends are taken from the statements themselves rather than recomputed,
  # so the bridge can never disagree with the pages it is explaining. Anything
  # the named lines fail to account for is surfaced as `residual_cents` instead
  # of being quietly absorbed — a bridge that always "closes" by construction
  # would tell you nothing.
  class ProfitVsCashService
    Line = Struct.new(:key, :amount_cents, :hint_values, keyword_init: true) do
      def zero? = amount_cents.zero?
    end

    VENDOR_PURCHASES_CATEGORY = "Vendor purchases"

    def initialize(start_date:, end_date:)
      @start_date = start_date
      @end_date   = end_date
    end

    # ── The two ends ──────────────────────────────────────────────────────

    # Identical arithmetic to the P&L page: revenue − (opening + purchases −
    # closing) − operating expenses. Inventory comes from the manual snapshots,
    # not the ledger, which is exactly why a ledger-only bridge cannot close.
    def net_profit_cents
      @net_profit_cents ||= gross_profit_cents - coa.total_operating_expenses_cents
    end

    def gross_profit_cents
      @gross_profit_cents ||= coa.total_revenue_cents - cogs_cents
    end

    def cogs_cents
      @cogs_cents ||= opening_inventory_cents + coa.purchases_cents - closing_inventory_cents
    end

    def cash_change_cents
      @cash_change_cents ||= cash_flow.net_change_cents
    end

    # ── The bridge ────────────────────────────────────────────────────────

    # Signed as "effect on cash relative to profit": negative means cash left
    # without profit noticing, positive means profit was charged without cash
    # leaving. Zero lines are dropped — an empty row explains nothing.
    def lines
      @lines ||= [
        Line.new(key: :inventory_build, amount_cents: -inventory_movement_cents,
                 hint_values: { opening: opening_inventory_cents, closing: closing_inventory_cents }),
        Line.new(key: :unpaid_purchases, amount_cents: unpaid_purchases_cents,
                 hint_values: { purchases: coa.purchases_cents, paid: vendor_cash_paid_cents }),
        Line.new(key: :unpaid_expenses, amount_cents: unpaid_expenses_cents),
        Line.new(key: :uncollected_income, amount_cents: uncollected_income_cents),
        Line.new(key: :financing, amount_cents: cash_flow.financing.total_cents),
        Line.new(key: :investing, amount_cents: cash_flow.investing.total_cents),
        Line.new(key: :equity_adjustments, amount_cents: equity_adjustments_cents),
        Line.new(key: :staff_balances, amount_cents: staff_balance_movement_cents,
                 hint_values: { earned: staff_earned_cents, paid: staff_paid_cents }),
        Line.new(key: :digital_payments, amount_cents: digital_payments_cents),
        Line.new(key: :ledger_only_expenses, amount_cents: ledger_only_expenses_cents,
                 hint_values: { ledger: coa.total_other_expense_cents, records: non_vendor_expense_records_cents + drawer_paid_delivery_discounts_cents })
      ].reject(&:zero?)
    end

    # Whatever the named lines do not explain. Should be zero; when it is not,
    # it is pointing at something real (a manual journal entry straight to an
    # equity or liability account, a reversal spanning the period boundary).
    def residual_cents
      @residual_cents ||= cash_change_cents - net_profit_cents - lines.sum(&:amount_cents)
    end

    def balanced?
      residual_cents.zero?
    end

    # ── Components ────────────────────────────────────────────────────────

    # Stock bought but not yet sold. Profit only ever saw the part that was
    # consumed (closing inventory reduces COGS); the cash went out regardless.
    def inventory_movement_cents
      @inventory_movement_cents ||= closing_inventory_cents - opening_inventory_cents
    end

    # Goods invoiced by suppliers but not yet settled: charged to Purchases
    # (5100) so profit is already down, while the money has not moved.
    def unpaid_purchases_cents
      @unpaid_purchases_cents ||= coa.purchases_cents - vendor_cash_paid_cents
    end

    # Expenses charged to the period but not paid in it — the divergence the
    # voucher split introduced. An expense recorded on account debits its
    # category and credits 2300, so profit is down while no cash has moved; the
    # payment voucher that settles it debits 2300 back, in whatever period the
    # money actually leaves.
    #
    # So the period's movement on 2300 is exactly "charged to profit here but
    # not paid here", which is what the bridge needs. An expense paid as it was
    # recorded accrues and clears within the same period and nets to nothing,
    # which is why this line stays at zero until someone uses the accrual.
    #
    # Deliberately read from the ledger rather than by comparing expense rows to
    # vouchers: 2300 is the account the two statements are already built from,
    # and a second way of counting the same thing would eventually disagree.
    #
    # Supplier invoices are not double-counted here — those credit supplier AP
    # (2001+), not 2300, and have their own line above.
    def unpaid_expenses_cents
      @unpaid_expenses_cents ||= begin
        scope = journal_lines.where(account_code: ::Accounting::JournalEntryService::ACCRUED_EXPENSES_CODE)
        scope.sum(:credit_cents) - scope.sum(:debit_cents)
      end
    end

    # The mirror on the revenue side: income recognised in the period and not
    # yet collected sits as a debit on 1170 until a receipt voucher clears it.
    # Revenue is up without the cash arriving, so it reduces cash against profit.
    def uncollected_income_cents
      @uncollected_income_cents ||= begin
        scope = journal_lines.where(account_code: ::Accounting::JournalEntryService::OTHER_RECEIVABLES_CODE)
        scope.sum(:credit_cents) - scope.sum(:debit_cents)
      end
    end

    # Both settlement paths — a payment against an invoice and a direct payment
    # against a supplier's standing balance — land in this one category.
    #
    # Only rows that named a treasury count: those are the ones whose money
    # moved on the day they were recorded. One left on account is a charge, not
    # a payment, and counting it here would report cash that never left — it is
    # picked up by `unpaid_expenses` instead. Every expense written by the
    # vendor-payment path names a treasury, so this changes nothing today; it
    # stops a hand-entered one on account from being read as cash.
    def vendor_cash_paid_cents
      @vendor_cash_paid_cents ||= expense_records_in_period
        .where.not(treasury_id: nil)
        .joins(:expense_category)
        .where(expense_categories: { name: VENDOR_PURCHASES_CATEGORY })
        .sum(:amount_cents)
    end

    # Cash moved straight against Retained Earnings rather than any revenue or
    # expense account, so the P&L never sees it.
    def equity_adjustments_cents
      @equity_adjustments_cents ||= asset_treasury_transactions.where(kind: "adjustment").sum(:amount_cents)
    end

    # Payroll is charged to profit when a month is finalized (credited to the
    # employee's own account) and leaves the treasury when a voucher pays them
    # (debited from it) — staff meals debit it too. Those rarely fall in the
    # same period: a salary finalized on the 31st and paid on the 2nd, or a
    # payment ahead of earnings. The period's net movement on the staff
    # accounts is exactly that gap: positive when more was earned than paid.
    def staff_balance_movement_cents
      @staff_balance_movement_cents ||= staff_earned_cents - staff_paid_cents
    end

    def staff_earned_cents
      @staff_earned_cents ||= staff_account_lines.sum(:credit_cents)
    end

    def staff_paid_cents
      @staff_paid_cents ||= staff_account_lines.sum(:debit_cents)
    end

    # Card and wallet takings clear Sales clearing (1160) rather than crediting
    # revenue, so they are cash arriving against revenue recognised elsewhere.
    def digital_payments_cents
      @digital_payments_cents ||= asset_treasury_transactions.where(kind: "online_payment").sum(:amount_cents)
    end

    # Operating expense on the P&L with no expense record behind it, because it
    # was posted straight to the ledger — loan interest, delivery billed on a
    # vendor invoice, or an entry written by hand. Those charge profit in a
    # period where no cash left, which is a real divergence.
    #
    def ledger_only_expenses_cents
      @ledger_only_expenses_cents ||= coa.total_other_expense_cents - non_vendor_expense_records_cents -
                                      drawer_paid_delivery_discounts_cents
    end

    # Delivery offers the restaurant covered: posted with the day's sales, with no
    # expense record, but the drawers did pay it out to the drivers.
    def drawer_paid_delivery_discounts_cents
      @drawer_paid_delivery_discounts_cents ||= begin
        scope = journal_lines.where(account_code: SystemAccount::DELIVERY_FEE_EXPENSE.code,
                                    journal_entries: { source_record_type: "Location" })
        scope.sum(:debit_cents) - scope.sum(:credit_cents)
      end
    end

    # Every expense record in the period, and every voucher paid straight to a
    # category: its cash left with it, so it is never a ledger-only charge. There is no longer a second state to
    # filter out: an expense that should not stand is deleted, not flagged, so
    # the rows here and the journal entries they wrote move together.
    def active_expense_records_cents
      @active_expense_records_cents ||= expense_records_in_period.sum(:amount_cents)
    end

    def expense_records_in_period
      ExpenseMovement
        .where(company_id: Current.company.id)
        .where(expense_date: @start_date..@end_date)
    end

    def non_vendor_expense_records_cents
      @non_vendor_expense_records_cents ||= active_expense_records_cents - vendor_cash_paid_cents
    end

    def opening_inventory_cents
      @opening_inventory_cents ||= opening_snapshot&.value_cents.to_i
    end

    def closing_inventory_cents
      @closing_inventory_cents ||= closing_snapshot&.value_cents.to_i
    end

    def opening_snapshot
      load_snapshots
      @opening_snapshot
    end

    def closing_snapshot
      load_snapshots
      @closing_snapshot
    end

    def coa
      @coa ||= ::Accounting::ChartOfAccountsService.new(start_date: @start_date, end_date: @end_date)
    end

    def cash_flow
      @cash_flow ||= ::Accounting::CashFlowService.new(start_date: @start_date, end_date: @end_date)
    end

    private

    # Same rule the P&L uses, including the guard for a range so short that both
    # ends resolve to the same snapshot — counting it twice would invent an
    # inventory movement of exactly zero and hide a real one.
    def load_snapshots
      return if defined?(@snapshots_loaded)

      @opening_snapshot = InventorySnapshot.where(company: Current.company).on_or_before(@start_date).first
      @closing_snapshot = InventorySnapshot.where(company: Current.company).on_or_before(@end_date).first
      @opening_snapshot = nil if @opening_snapshot && @closing_snapshot &&
                                 @opening_snapshot.id == @closing_snapshot.id
      @snapshots_loaded = true
    end

    # Excludes both AP and AR ledger treasuries — neither is real cash, so
    # their invoice/payment/credit-note legs must not count as cash movement.
    def asset_treasury_transactions
      ::TreasuryTransaction
        .joins(:treasury)
        .where(treasuries: { company_id: Current.company.id })
        .where.not(treasuries: { treasury_type: ::Treasury::LEDGER_TYPES })
        .where(occurred_on: @start_date..@end_date)
    end

    def staff_account_lines
      journal_lines.where(account_code: ::User.unscoped.where(company_id: Current.company.id).select(:wages_account_code))
    end

    def journal_lines
      ::JournalEntryLine
        .joins(:journal_entry)
        .where(journal_entries: { company_id: Current.company.id, date: @start_date..@end_date })
    end
  end
end
