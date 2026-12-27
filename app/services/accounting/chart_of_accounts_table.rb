# frozen_string_literal: true

module Accounting
  # The chart of accounts page as a table: account types, each split into the
  # sections the trial balance uses, with the balances ChartOfAccountsService
  # reports. Cash drawers get a section of their own — there is one per cashier,
  # and they would bury the safes and wallets.
  class ChartOfAccountsTable
    # An account type or one section of it.
    Group = Struct.new(:key, :lines, keyword_init: true) do
      def total_cents = lines.sum(&:balance_cents)
      def nonzero_count = lines.count { |line| !line.balance_cents.zero? }
      # Nothing in it carries a balance, so it goes away with the zero accounts.
      def empty? = nonzero_count.zero?
    end

    Type = Struct.new(:key, :sections, keyword_init: true) do
      def total_cents = sections.sum(&:total_cents)
    end

    def initialize(chart)
      @chart = chart
    end

    def types
      @types ||= [
        type("asset", cash: cash_lines, drawers: drawer_lines, other_assets: ledger_only_asset_lines,
                      fixed_assets: @chart.non_current_asset_lines),
        type("liability", suppliers: @chart.ap_liability_lines, staff: [@chart.staff_balance_line].compact,
                          loans: @chart.loan_liability_lines, other_liabilities: @chart.other_liability_lines),
        type("equity", equity: @chart.equity_lines),
        type("revenue", revenue: @chart.revenue_lines),
        type("expense", purchases: purchase_lines, payroll: @chart.payroll_expense_lines,
                        operating_expenses: @chart.other_expense_lines)
      ].reject { |type| type.sections.empty? }
    end

    def net_income_cents = @chart.net_income_cents

    # Whether the account has journal lines for the general ledger to show.
    # Lines that stand for several accounts, or for a residual, have no ledger
    # that would add up to them.
    def ledger?(line)
      return false if %w[staff_accounts retained_earnings].include?(line.subtype)

      posted_keys.include?(line.ledger_key)
    end

    private

    def type(key, **sections)
      groups = sections.reject { |_, lines| lines.empty? }
        .map { |name, lines| Group.new(key: name.to_s, lines: lines.sort_by { |line| [line.code.to_i, line.name.to_s] }) }
      Type.new(key: key, sections: groups)
    end

    def treasury_lines = @chart.current_asset_lines.select(&:treasury_id)
    def drawer_lines = treasury_lines.select { |line| line.subtype == "cash_drawer" }
    def cash_lines = treasury_lines - drawer_lines
    def ledger_only_asset_lines = @chart.current_asset_lines - treasury_lines
    def purchase_lines = @chart.expense_lines - @chart.operating_expense_lines

    def posted_keys = @posted_keys ||= TrialBalanceService.posted_keys.to_set
  end
end
