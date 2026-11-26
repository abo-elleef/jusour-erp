# frozen_string_literal: true

# Units redesign, step 1: make room for stock kept in the smallest unit.
#
# - Quantities stored in an ingredient's main unit get precision 15 (10,000 L of
#   oil is 10,000,000 ml, which overflows precision 10 at scale 3).
# - Cost per main unit becomes a decimal number of cents (10 decimals): a gram of mayo costs
#   8.83 piastres, and rounding that per gram would be a 2%+ error. Money is
#   rounded to whole cents only where a line total is worked out.
# - ingredients.count_unit_id: the unit stock takes, count sheets and transfers
#   default to (the purchase unit stays the ingredient_units.purchase_unit flag).
#
# Behaviour does not change: every value keeps its meaning.
class UnitsRedesignPrecision < ActiveRecord::Migration[7.1]
  QUANTITIES = {
    ingredients: %i[quantity_on_hand reorder_threshold max_quantity],
    ingredient_locations: %i[quantity_on_hand reorder_threshold max_quantity],
    stock_adjustments: %i[quantity_delta balance_after],
    stock_batches: %i[quantity_received quantity_remaining],
    stock_take_items: %i[expected_quantity counted_quantity variance],
    stock_transfer_lines: %i[quantity_requested quantity_sent quantity_received counted_quantity],
    stock_transfer_shipment_lines: %i[quantity_sent quantity_received],
    stock_transfer_template_lines: %i[default_quantity],
    manufacturing_runs: %i[runs_count main_input_quantity],
    manufacturing_templates: %i[yield_quantity],
    manufacturing_template_lines: %i[quantity_used],
    vendor_invoice_lines: %i[quantity],
    vendor_credit_note_lines: %i[quantity],
    customer_invoice_lines: %i[quantity],
    credit_note_lines: %i[quantity],
    recipes: %i[quantity_used],
    modifier_recipes: %i[quantity],
    combination_recipe_lines: %i[quantity]
  }.freeze

  # Cost (in cents) of one main unit.
  COSTS = {
    ingredients: %i[cost_per_unit_cents],
    stock_batches: %i[cost_per_unit_cents provisional_cost_per_unit_cents],
    stock_adjustments: %i[unit_cost_cents],
    supplier_ingredients: %i[price_cents],
    supplier_price_histories: %i[price_cents]
  }.freeze

  def up
    QUANTITIES.each do |table, columns|
      columns.each do |column|
        scale = column_scale(table, column) || 3
        change_column table, column, :decimal, precision: 15 + (scale - 3), scale: scale
      end
    end

    COSTS.each do |table, columns|
      columns.each { |column| change_column table, column, :decimal, precision: 24, scale: 10 }
    end

    add_reference :ingredients, :count_unit, type: :uuid, foreign_key: { to_table: :units }, null: true
  end

  def down
    remove_reference :ingredients, :count_unit, foreign_key: { to_table: :units }

    COSTS.each do |table, columns|
      columns.each do |column|
        execute "UPDATE #{table} SET #{column} = ROUND(#{column}) WHERE #{column} IS NOT NULL"
        change_column table, column, (column == :provisional_cost_per_unit_cents ? :bigint : :integer)
      end
    end
    # Quantity widening is left in place: narrowing could fail on real data.
  end

  private

  def column_scale(table, column)
    connection.columns(table).find { |c| c.name == column.to_s }&.scale
  end
end
