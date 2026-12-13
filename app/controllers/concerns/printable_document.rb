# frozen_string_literal: true

# A document printed from the browser in one of two sizes: an 80 mm thermal
# roll (the order receipt's print_receipt layout) or an A4 sheet. The page opens
# the print dialog on load (auto-print). Each controller renders its own
# `print_80mm` / `print_a4` templates.
module PrintableDocument
  PRINT_SIZES = %w[80mm a4].freeze

  private

  def render_print_document
    @print_size = params[:size].presence_in(PRINT_SIZES) || "a4"
    render "print_#{@print_size}", layout: (@print_size == "80mm" ? "print_receipt" : "print_a4")
  end
end
