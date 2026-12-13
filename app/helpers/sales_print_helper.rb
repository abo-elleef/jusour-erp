# frozen_string_literal: true

# Lines of a customer invoice or credit note, shaped once for both printed
# sizes. A bundle is one priced row with its products under it by quantity only
# (each product's share of the bundle price reads oddly on paper — same rule as
# the invoice page's print-hide).
module SalesPrintHelper
  PrintRow = Struct.new(:name, :quantity, :unit_price_cents, :total_cents, :children, keyword_init: true)

  def sales_print_rows(document)
    case document
    when CustomerInvoice
      lines = document.customer_invoice_lines.includes(:ingredient).to_a
      bundles = document.customer_invoice_bundles.map do |bundle|
        [bundle, bundle.unit_price_cents, bundle.total_cents, :customer_invoice_bundle_id]
      end
    when CreditNote
      lines = document.credit_note_lines.includes(:ingredient).to_a
      by_bundle = lines.select(&:bundled?).group_by(&:credit_note_bundle_id)
      bundles = document.credit_note_bundles.map do |bundle|
        amount = Array(by_bundle[bundle.id]).sum(&:line_total_cents)
        unit = bundle.quantity.to_i.positive? ? (amount.to_d / bundle.quantity).round : nil
        [bundle, unit, amount, :credit_note_bundle_id]
      end
    else
      raise ArgumentError, "not a sales document: #{document.class}"
    end

    loose = lines.reject(&:bundled?).map do |line|
      PrintRow.new(name: line.ingredient.name, quantity: sales_print_quantity(line),
                   unit_price_cents: line.unit_price_cents, total_cents: line.line_total_cents, children: [])
    end
    bundled = bundles.map do |bundle, unit_cents, total_cents, key|
      children = lines.select { |line| line.bundled? && line.public_send(key) == bundle.id }
                      .map { |line| PrintRow.new(name: line.ingredient.name, quantity: sales_print_quantity(line), children: []) }
      PrintRow.new(name: bundle.name, quantity: bundle.quantity.to_s, unit_price_cents: unit_cents,
                   total_cents: total_cents, children: children)
    end
    loose + bundled
  end

  # :draft or :void for the loud line on a document that is not final, else nil.
  def sales_print_mark(document)
    return :void if document.status == "void"
    return :draft if document.status.in?(%w[draft pending_payment_confirmation])

    nil
  end

  private

  def sales_print_quantity(line)
    "#{sales_quantity_value(line.quantity)} #{ingredient_unit_label(line.unit.presence || line.ingredient.unit)}".strip
  end
end
