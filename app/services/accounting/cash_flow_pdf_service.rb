# frozen_string_literal: true

module Accounting
  # The cash flow statement (CashFlowService) as a PDF.
  class CashFlowPdfService
    include StatementPdfLayout

    def initialize(cf, start_date, end_date, company)
      @cf = cf
      @start = start_date
      @end = end_date
      @company = company
    end

    private

    def render_body
      render_section @cf.operating, t("operating_activities")
      @pdf.move_down 12
      render_section @cf.investing, t("investing_activities")
      @pdf.move_down 12
      render_section @cf.financing, t("financing_activities")
      @pdf.move_down 20

      subtotal_row t("beginning_balance"), @cf.beginning_balance_cents
      subtotal_row t("net_change"), @cf.net_change_cents
      grand_total_row t("ending_balance"), @cf.ending_balance_cents
    end

    def render_section(section, heading)
      section_heading heading
      if section.lines.any?
        amount_rows(section.lines.map { |line| [line.label, line.amount_cents] })
      else
        @pdf.text ar(t("no_activity")), size: 9, color: GRAY, align: side
        @pdf.move_down 4
      end
      total_row t("net_#{section.name}"), section.total_cents, color: tone(section.total_cents)
    end

    def statement_title = t("title")
    def date_subtitle = period_label(@start, @end)
    def t(key) = I18n.t("accounting.cash_flow.#{key}")
  end
end
