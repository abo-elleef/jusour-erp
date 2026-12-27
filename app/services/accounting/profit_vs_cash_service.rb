# frozen_string_literal: true

module Accounting
  # Bridges the two numbers owners most often think should match and don't:
  # the P&L's net profit and the cash flow statement's net change in cash.
  #
  # Read from the journal. Every entry balances, so whatever profit and cash do
  # not share sits on a balance sheet account: a supplier still owed, a salary
  # not yet paid out, a drawing. Each line is the period's movement on one such
  # group of accounts, credit positive: owing more kept cash in, owning more
  # took it out. Only stock is not a ledger account; it comes from the manual
  # snapshots, as it does on the P&L.
  #
  # Both ends are taken from the statements themselves rather than recomputed,
  # so the bridge can never disagree with the pages it is explaining. Accounts
  # no line names are left in `residual_cents` rather than absorbed: a bridge
  # that always closes by construction would tell you nothing.
  class ProfitVsCashService
    Line = Struct.new(:key, :amount_cents, :hint_values, keyword_init: true) do
      def zero? = amount_cents.zero?
    end

    PROFIT_TYPES = %w[revenue expense].freeze
    # Fixed assets are numbered from 1600 up; treasuries stay below.
    FIXED_ASSET_CODES = (1600..1999)

    # One journal account's period totals.
    Movement = Struct.new(:code, :type, :treasury_type, :debit_cents, :credit_cents, keyword_init: true) do
      def net_cents = credit_cents - debit_cents
      def cash? = treasury_type.present? && ::Treasury::LEDGER_TYPES.exclude?(treasury_type)
      def profit? = PROFIT_TYPES.include?(type)
    end

    def initialize(start_date:, end_date:)
      @start_date = start_date
      @end_date   = end_date
    end

    # ── The two ends ──────────────────────────────────────────────────────

    # Identical arithmetic to the P&L page: revenue − (opening + purchases −
    # closing) − operating expenses.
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
        Line.new(key: :inventory_build, amount_cents: opening_inventory_cents - closing_inventory_cents,
                 hint_values: { opening: opening_inventory_cents, closing: closing_inventory_cents }),
        account_line(:unpaid_purchases),
        account_line(:unpaid_expenses),
        account_line(:staff_balances),
        account_line(:sales_in_transit),
        account_line(:uncollected_income),
        account_line(:customers),
        account_line(:shipping_companies),
        account_line(:sales_tax),
        account_line(:financing),
        account_line(:loans),
        account_line(:investing),
        account_line(:equity_adjustments),
        Line.new(key: :drawer_timing, amount_cents: drawer_timing_cents),
        Line.new(key: :ledger_corrections, amount_cents: ledger_corrections_cents)
      ].reject(&:zero?)
    end

    # Whatever the named lines do not explain. Should be zero; when it is not,
    # it is pointing at something real: an entry on an account no line covers,
    # or money a treasury moved that the journal did not, or on another date.
    def residual_cents
      @residual_cents ||= cash_change_cents - net_profit_cents - lines.sum(&:amount_cents)
    end

    def balanced?
      residual_cents.zero?
    end

    def coa
      @coa ||= ::Accounting::ChartOfAccountsService.new(start_date: @start_date, end_date: @end_date)
    end

    def cash_flow
      @cash_flow ||= ::Accounting::CashFlowService.new(start_date: @start_date, end_date: @end_date)
    end

    private

    def account_line(key)
      rows = grouped_movements.fetch(key, [])
      Line.new(key: key, amount_cents: rows.sum(&:net_cents),
               hint_values: { credits: rows.sum(&:credit_cents), debits: rows.sum(&:debit_cents) })
    end

    def grouped_movements
      @grouped_movements ||= movements.reject { |m| m.cash? || m.profit? }.group_by { |m| line_key(m) }
    end

    # Which line an account belongs to; nil leaves it in the residual.
    def line_key(movement)
      case movement.treasury_type
      when "supplier_ap"         then return :unpaid_purchases
      when "customer_ar"         then return :customers
      when "shipping_company_ar" then return :shipping_companies
      end

      case movement.code
      when SystemAccount::ACCRUED_EXPENSES.code  then :unpaid_expenses
      when SystemAccount::OTHER_RECEIVABLES.code then :uncollected_income
      when SystemAccount::SALES_CLEARING.code    then :sales_in_transit
      when SystemAccount::TAX_PAYABLE.code       then :sales_tax
      when SystemAccount::EQUITY.code            then :equity_adjustments
      when SystemAccount::CAPITAL.code           then :financing
      # Bought on credit, the asset and the debt cancel until it is paid for.
      when SystemAccount::EQUIPMENT_PAYABLE.code, FIXED_ASSET_CODES then :investing
      when *partner_codes then :financing
      when *loan_codes    then :loans
      when *staff_codes   then :staff_balances
      end
    end

    # Per account, the period's journal without the correction entries.
    def movements
      @movements ||= journal_lines
        .where.not(journal_entry_id: correction_entry_ids)
        .left_joins(:treasury)
        .group("journal_entry_lines.account_code", "journal_entry_lines.account_type", "treasuries.treasury_type")
        .pluck("journal_entry_lines.account_code", "journal_entry_lines.account_type", "treasuries.treasury_type",
               Arel.sql("SUM(journal_entry_lines.debit_cents)"), Arel.sql("SUM(journal_entry_lines.credit_cents)"))
        .map do |code, type, treasury_type, debit, credit|
          Movement.new(code: code, type: type, treasury_type: treasury_type, debit_cents: debit.to_i, credit_cents: credit.to_i)
        end
    end

    # A drawer's money is journaled on the date it was counted and moves its
    # treasury on the date of its shift. Counted after midnight on the last
    # night of the period, the two fall on either side of its edge.
    def drawer_timing_cents
      @drawer_timing_cents ||= begin
        moved = cash_flow_transactions.where(source_record_type: "CashDrawerSession").sum(:amount_cents)
        posted = journal_lines.joins(:treasury)
          .where(journal_entries: { source_record_type: "CashDrawerSession" })
          .where.not(treasuries: { treasury_type: ::Treasury::LEDGER_TYPES })
          .sum("journal_entry_lines.debit_cents - journal_entry_lines.credit_cents")
        moved - posted.to_i
      end
    end

    # Entries that put old balances right without any money moving. Shown as one
    # line, the profit they changed: spread over the lines above they would read
    # as suppliers paid and safes emptied in this period.
    def ledger_corrections_cents
      @ledger_corrections_cents ||= journal_lines
        .where(journal_entry_id: correction_entry_ids, account_type: PROFIT_TYPES)
        .sum("journal_entry_lines.debit_cents - journal_entry_lines.credit_cents").to_i
    end

    def correction_entry_ids
      @correction_entry_ids ||= ::AuditLogEntry
        .where(company_id: Current.company.id, action: SaqrLedgerAlignment::AUDIT_ACTION).pluck(:record_id)
    end

    def partner_codes = @partner_codes ||= ::Partner.where(company_id: Current.company.id).pluck(:account_code)
    def loan_codes    = @loan_codes ||= ::Loan.where(company_id: Current.company.id).pluck(:account_code)
    def staff_codes   = @staff_codes ||= ::User.unscoped.where(company_id: Current.company.id).pluck(:wages_account_code)

    def opening_inventory_cents = stock_snapshots.first&.value_cents.to_i
    def closing_inventory_cents = stock_snapshots.last&.value_cents.to_i

    # The same counts the P&L uses.
    def stock_snapshots
      @stock_snapshots ||= InventorySnapshot.for_period(@start_date, @end_date)
    end

    # Excludes the AP and AR ledger treasuries — neither is real cash.
    def cash_flow_transactions
      ::TreasuryTransaction
        .joins(:treasury)
        .where(treasuries: { company_id: Current.company.id })
        .where.not(treasuries: { treasury_type: ::Treasury::LEDGER_TYPES })
        .where(occurred_on: @start_date..@end_date)
    end

    def journal_lines
      ::JournalEntryLine
        .joins(:journal_entry)
        .where(journal_entries: { company_id: Current.company.id, date: @start_date..@end_date })
    end
  end
end
