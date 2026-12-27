# frozen_string_literal: true

require "prawn/table"

module Accounting
  # The page the financial statement PDFs share: header, headed sections of
  # label and amount rows, totals, page numbers. The including class sets
  # @company and implements #statement_title, #date_subtitle and #render_body.
  #
  # Prawn draws characters left to right as stored, so every string that may be
  # Arabic goes through #ar (joined letters, right-to-left order), as in
  # PdfReportService. In Arabic the page is mirrored: names right, amounts left.
  module StatementPdfLayout
    FONT_PATH = Rails.root.join("vendor/fonts/NotoNaskhArabic-Regular.ttf").to_s

    AMBER = "D97706"
    GRAY  = "6B7280"
    DARK  = "111827"
    GREEN = "065F46"
    RED   = "991B1B"
    LIGHT = "F9FAFB"

    CODE_WIDTH = 44
    AMOUNT_SHARE = 0.28

    def render
      Prawn::Document.new(page_size: "A4", margin: [40, 50, 40, 50]) do |pdf|
        @pdf = pdf
        pdf.font_families.update("Noto" => { normal: FONT_PATH, bold: FONT_PATH })
        pdf.font "Noto"

        render_header
        pdf.move_down 20
        render_body
        pdf.number_pages "<page> / <total>", at: [0, 0], width: pdf.bounds.width, align: other_side, size: 8, color: GRAY
      end.render
    end

    private

    def render_header
      @pdf.text ar(@company.name), size: 18, color: DARK, align: side
      @pdf.text ar(statement_title), size: 13, color: GRAY, align: side
      @pdf.text ar(date_subtitle), size: 10, color: GRAY, align: side
      @pdf.move_down 4
      @pdf.stroke_color AMBER
      @pdf.stroke_horizontal_rule
    end

    def section_heading(title)
      # Never leave a heading alone at the foot of a page.
      @pdf.start_new_page if @pdf.cursor < 60
      row_table([[title, ""]], size: 10, padding: [3, 4], background_color: LIGHT, border_width: 0)
    end

    # rows: [label, cents], or [code, label, cents] for accounts.
    def amount_rows(rows)
      return if rows.empty?

      row_table(rows.map { |*labels, cents| [*labels, fmt(cents)] }, striped: true, size: 9, padding: [3, 8], border_width: 0)
    end

    def subtotal_row(label, cents)
      row_table([[label, fmt(cents)]], size: 9, padding: [4, 8], borders: [:bottom], border_color: "DDDDDD", text_color: GRAY)
    end

    def total_row(label, cents, color: DARK)
      row_table([[label, fmt(cents)]], size: 10, padding: [5, 8], borders: [:top], border_width: 2,
                                       border_color: "374151", text_color: color)
    end

    def grand_total_row(label, cents, color: DARK)
      row_table([[label, fmt(cents)]], size: 11, padding: [6, 8], borders: [:top], border_width: 2,
                                       border_color: AMBER, text_color: color)
    end

    # The amount is the last cell and keeps to the outer edge. One line per row:
    # a wrapped Arabic line would come out bottom-up, so a long name shrinks.
    def row_table(rows, striped: false, **cell_style)
      amount_width = @pdf.bounds.width * AMOUNT_SHARE
      widths = [@pdf.bounds.width - amount_width, amount_width]
      widths = [CODE_WIDTH, widths[0] - CODE_WIDTH, amount_width] if rows.first.size == 3
      data = rows.map { |*labels, amount| [*labels.map { |label| ar(label) }, amount] }
      if rtl?
        data = data.map(&:reverse)
        widths = widths.reverse
      end

      @pdf.table(data, width: widths.sum, column_widths: widths,
        cell_style: { text_color: DARK, single_line: true, overflow: :shrink_to_fit, min_font_size: 5 }.merge(cell_style)) do |table|
          table.cells.align = side
          table.column(rtl? ? 0 : -1).align = other_side
          table.row_colors = %w[FFFFFF F8F8F8] if striped
        end
    end

    def period_label(from, to) = "#{date_label(from)} – #{date_label(to)}"

    # Numeric in Arabic: the date stays one left-to-right run, so the two ends
    # of a period cannot swap words.
    def date_label(date) = I18n.l(date, format: rtl? ? "%d/%m/%Y" : :long)

    # Negatives in parentheses.
    def fmt(cents)
      amount = Money.new(cents.to_i.abs).format(symbol: false)
      cents.to_i.negative? ? "(#{amount})" : amount
    end

    def tone(cents) = cents.negative? ? RED : GREEN
    def rtl? = I18n.locale.to_s.start_with?("ar")
    def side = rtl? ? :right : :left
    def other_side = rtl? ? :left : :right
    def ar(text) = ::Printing::Escpos::Bidi.visual_for_print(text)
  end
end
