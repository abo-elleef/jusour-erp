# frozen_string_literal: true

module Accounting
  # The chart of accounts page as a table: account types, each split into the
  # sections the trial balance uses. Assets, liabilities and equity are the
  # balance sheet's on the end date; revenue and expenses are the P&L's over the
  # period. Cash drawers get a section of their own — there is one per cashier,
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

    def initialize(start_date:, end_date:)
      @sheet = BalanceSheetService.new(as_of: end_date, include_zero: true)
      @chart = ChartOfAccountsService.new(start_date: start_date, end_date: end_date)
    end

    def types
      @types ||= [
        type("asset", **sections(@sheet.current_asset_lines + @sheet.non_current_asset_lines,
                                 %i[cash drawers customers couriers other_assets fixed_assets])),
        type("liability", **sections(@sheet.liability_lines, %i[suppliers staff loans other_liabilities])),
        type("equity", equity: @sheet.equity_lines),
        type("revenue", revenue: @chart.revenue_lines),
        type("expense", purchases: purchase_lines, payroll: @chart.payroll_expense_lines,
                        operating_expenses: @chart.other_expense_lines)
      ].reject { |type| type.sections.empty? }
    end

    def net_income_cents = @chart.net_income_cents

    # Whether the account has journal lines for the general ledger to show.
    # Lines that stand for several accounts have no ledger key.
    def ledger?(line) = posted_keys.include?(line.ledger_key)

    private

    def type(key, **sections)
      groups = sections.reject { |_, lines| lines.empty? }
        .map { |name, lines| Group.new(key: name.to_s, lines: lines.sort_by { |line| [line.code || Float::INFINITY, line.name.to_s] }) }
      Type.new(key: key, sections: groups)
    end

    def sections(lines, keys)
      grouped = lines.group_by { |line| line.treasury&.treasury_type == "cash_drawer" ? :drawers : line.subtype.to_sym }
      keys.to_h { |key| [key, grouped.fetch(key, [])] }
    end

    def purchase_lines = @chart.expense_lines - @chart.operating_expense_lines

    def posted_keys = @posted_keys ||= TrialBalanceService.posted_keys.to_set
  end
end
