# frozen_string_literal: true

module InventoryReportsHelper
  # Quantities in the valued inventory reports: up to 3 decimals, no trailing zeros.
  def report_qty(quantity)
    return "—" if quantity.nil?

    ltr_number(number_with_precision(quantity, precision: 3, strip_insignificant_zeros: true, delimiter: ","))
  end

  # A main-unit quantity as one decimal in the count unit, for tables that are
  # compared down a column. Hovering gives the exact packs and leftovers. An
  # amount too small for two places keeps two significant digits instead, so it
  # never reads as 0.
  def count_unit_number(ingredient, quantity)
    number = ingredient.from_base(quantity, ingredient.default_count_unit)
    small = number.nonzero? && number.abs < BigDecimal("0.01")
    text = number_with_precision(number, precision: 2, significant: small, strip_insignificant_zeros: true, delimiter: ",")
    tag.span(text, dir: "ltr", title: format_stock_in_count_unit(ingredient, quantity))
  end

  # Marks a value built from a reconstructed (not recorded) unit cost.
  def estimated_cost_mark(count)
    return "" unless count.to_i.positive?

    tag.span("*", class: "text-amber-600 font-bold", title: t("inventory.reports.shared.estimated_hint"))
  end
end
