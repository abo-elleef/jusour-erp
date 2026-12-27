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

  # A cost per main unit (cents), quoted for one of the unit stock_chips counts
  # in, so a price reads against the quantity beside it: "45.00 / carton".
  def stock_unit_cost(ingredient, cents)
    pack = ingredient.display_pack_unit_record
    pack = nil if pack && pack.base_units_per_unit.to_d < 1
    cents = cents.to_d * pack.base_units_per_unit.to_d if pack

    tag.span(class: "inline-flex items-center gap-1.5 whitespace-nowrap") do
      safe_join([
        tag.span(format_money(cents)),
        tag.span("/", class: "text-gray-300"),
        tag.span(ingredient_unit_label(pack&.unit || ingredient.unit), class: ApplicationHelper::STOCK_UNIT_CHIP_CLASS)
      ])
    end
  end

  # Marks a value built from a reconstructed (not recorded) unit cost.
  def estimated_cost_mark(count)
    return "" unless count.to_i.positive?

    tag.span("*", class: "text-amber-600 font-bold", title: t("inventory.reports.shared.estimated_hint"))
  end
end
