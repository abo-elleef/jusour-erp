# frozen_string_literal: true

module ManufacturingHelper
  # One template input line priced at its ingredient's standard cost
  # (cost_per_unit_cents per base unit). Zero for a blank or unpriced line.
  def manufacturing_line_cost_cents(line)
    return 0 if line.ingredient.nil? || line.quantity_used.blank?

    (line.base_quantity_used * line.ingredient.cost_per_unit_cents.to_d).round
  end
end
