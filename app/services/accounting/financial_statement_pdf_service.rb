# frozen_string_literal: true

module Accounting
  # The P&L (from ChartOfAccountsService) and the balance sheet (from
  # BalanceSheetService) as PDFs.
  class FinancialStatementPdfService
    include StatementPdfLayout

    # stock: the P&L's opening and closing counts (InventorySnapshot.for_period).
    def initialize(type, statement, start_date, end_date, company, stock: [])
      @opening_count, @closing_count = stock
      @type = type
      @statement = statement
      @start = start_date
      @end = end_date
      @company = company
    end

    private

    def render_body
      case @type
      when :profit_loss   then render_profit_loss
      when :balance_sheet then render_balance_sheet
      end
    end

    # The page's own steps, so both end on the same profit. What is taken off
    # is written as a negative.
    def render_profit_loss
      opening = @opening_count&.value_cents.to_i
      closing = @closing_count&.value_cents.to_i
      cost_of_goods = opening + @statement.purchases_cents - closing
      gross_profit = @statement.gross_profit_cents(opening_cents: opening, closing_cents: closing)
      net_profit = gross_profit - @statement.total_operating_expenses_cents

      section_heading trading("revenue_section")
      account_rows(@statement.revenue_lines)
      total_row trading("net_sales"), @statement.total_revenue_cents
      @pdf.move_down 12

      section_heading trading("cogs_section")
      amount_rows([
        [count_label("opening_stock", @opening_count), opening],
        [trading("purchases"), @statement.purchases_cents],
        [count_label("closing_stock", @closing_count), -closing]
      ])
      total_row trading("total_cogs"), -cost_of_goods
      grand_total_row trading("gross_profit"), gross_profit, color: tone(gross_profit)
      @pdf.move_down 12

      section_heading trading("expenses_section")
      account_rows(@statement.payroll_expense_lines + @statement.other_expense_lines)
      total_row trading("operating_expenses"), -@statement.total_operating_expenses_cents
      @pdf.move_down 12

      grand_total_row trading("net_profit"), net_profit, color: tone(net_profit)
    end

    def count_label(key, count) = [trading(key), (date_label(count.snapshot_date) if count)].compact.join(" ")
    def trading(key) = t("trading.#{key}")

    def render_balance_sheet
      section_heading t("current_assets")
      account_rows(@statement.current_asset_lines)
      subtotal_row t("total_current_assets"), @statement.total_current_assets_cents

      if @statement.non_current_asset_lines.any?
        @pdf.move_down 10
        section_heading t("non_current_assets")
        account_rows(@statement.non_current_asset_lines)
        subtotal_row t("total_non_current_assets"), @statement.total_non_current_assets_cents
      end

      total_row t("total_assets"), @statement.total_assets_cents
      @pdf.move_down 16

      section_heading t("liabilities")
      account_rows(@statement.liability_lines)
      total_row t("total_liabilities"), @statement.total_liabilities_cents
      @pdf.move_down 16

      section_heading t("equity")
      account_rows(@statement.equity_lines)
      total_row t("total_equity"), @statement.total_equity_cents
      @pdf.move_down 20

      grand_total_row t("liabilities_plus_equity"), @statement.total_liabilities_and_equity_cents
    end

    def account_rows(lines)
      amount_rows(lines.map { |line| [line.code.to_s, line.name, line.balance_cents] })
    end

    def statement_title = t("#{@type}_title")

    def date_subtitle
      @type == :profit_loss ? period_label(@start, @end) : "#{t('as_of')} #{date_label(@end)}"
    end

    def t(key) = I18n.t("accounting.financial_statements.#{key}")
  end
end
