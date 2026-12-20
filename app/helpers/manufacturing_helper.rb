# frozen_string_literal: true

module ManufacturingHelper
  # One template input line priced at its ingredient's standard cost
  # (cost_per_unit_cents per base unit). Zero for a blank or unpriced line.
  def manufacturing_line_cost_cents(line)
    return 0 if line.ingredient.nil? || line.quantity_used.blank?

    (line.base_quantity_used * line.ingredient.cost_per_unit_cents.to_d).round
  end

  # The template's input lines, most expensive first (blank and unpriced lines
  # last). Left in their own order for someone who may not see costs, so the
  # order gives nothing away.
  def manufacturing_lines_by_cost(template)
    lines = template.manufacturing_template_lines.to_a
    return lines unless can_see_inventory_costs?

    lines.sort_by.with_index { |line, index| [-manufacturing_line_cost_cents(line), index] }
  end
end
