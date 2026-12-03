# frozen_string_literal: true

module Accounting
  # The Profit & Loss statement side by side per branch: one column per branch
  # (warehouses included), one for what belongs to no branch, and a total.
  #
  # Every column is the same ChartOfAccountsService the P&L uses, narrowed to
  # that branch's journal entries, and the total column is that service with no
  # narrowing at all. A journal entry has exactly one branch or none, so the
  # columns split the ledger without overlap and always add up to the total —
  # which is the P&L's own figure.
  #
  # Stock on hand is counted for the whole company (InventorySnapshot has no
  # branch), so the stock change that turns purchases into cost of goods sold
  # sits in the company-wide column only. That keeps the total's gross and net
  # profit equal to the P&L's.
  class BranchProfitLossService
    Column = Struct.new(:key, :label, :location, :coa, :stock_change_cents, keyword_init: true) do
      def total? = key == :total
      def company_wide? = key == JournalEntry::COMPANY_WIDE

      def revenue_cents = coa.total_revenue_cents
      def purchases_cents = coa.purchases_cents
      def cogs_cents = purchases_cents + stock_change_cents
      def gross_profit_cents = revenue_cents - cogs_cents
      def payroll_cents = coa.total_payroll_expense_cents
      def other_expenses_cents = coa.total_other_expense_cents
      def operating_expenses_cents = coa.total_operating_expenses_cents
      def net_profit_cents = gross_profit_cents - operating_expenses_cents

      def amount_for(section, code)
        lines = case section
                when :revenue then coa.revenue_lines
                when :payroll then coa.payroll_expense_lines
                when :other   then coa.other_expense_lines
                end
        lines.find { |l| l.code == code }&.balance_cents.to_i
      end
    end

    Row = Struct.new(:code, :name, keyword_init: true)

    attr_reader :start_date, :end_date

    def initialize(start_date:, end_date:, opening_stock_cents: 0, closing_stock_cents: 0)
      @start_date = start_date
      @end_date = end_date
      @stock_change_cents = opening_stock_cents.to_i - closing_stock_cents.to_i
    end

    # Active branches always get a column, so a branch with nothing booked shows
    # zeros rather than vanishing; an inactive one only when it has entries in
    # the period.
    def columns
      @columns ||= begin
        branch_columns = Location.ordered.filter_map do |location|
          coa = coa_for(location.id)
          next unless location.active? || activity?(coa)

          Column.new(key: location.id, label: location.name, location: location, coa: coa,
                     stock_change_cents: 0)
        end

        branch_columns + [
          Column.new(key: JournalEntry::COMPANY_WIDE,
                     label: I18n.t("accounting.shared.whole_company"),
                     coa: coa_for(JournalEntry::COMPANY_WIDE),
                     stock_change_cents: @stock_change_cents),
          Column.new(key: :total, label: I18n.t("shared.total"),
                     coa: total_coa, stock_change_cents: @stock_change_cents)
        ]
      end
    end

    def total_column = columns.last

    # Rows come from the total column: any account with a balance anywhere has
    # one there, and a branch without it reads as zero.
    def revenue_rows = rows_from(total_coa.revenue_lines)
    def payroll_rows = rows_from(total_coa.payroll_expense_lines)
    def other_expense_rows = rows_from(total_coa.other_expense_lines)

    private

    def total_coa
      @total_coa ||= ChartOfAccountsService.new(start_date: @start_date, end_date: @end_date)
    end

    def coa_for(location)
      ChartOfAccountsService.new(start_date: @start_date, end_date: @end_date, location: location)
    end

    def activity?(coa)
      coa.revenue_lines.any? || coa.expense_lines.any?
    end

    def rows_from(lines)
      lines.map { |l| Row.new(code: l.code, name: l.name) }
    end
  end
end
