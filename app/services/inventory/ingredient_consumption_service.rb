# frozen_string_literal: true

module Inventory
  # Per-ingredient consumption over a date range, comparing what the sales
  # *should* have used (theoretical, from recipes × units sold on completed
  # orders) against what physically left inventory (actual, from "consumption"
  # stock adjustments). Shared by the Variance report and the Sales & Consumption
  # report so both always agree.
  #
  # category_id (optional): theoretical counts only that menu category's lines,
  # and only ingredients it used are listed. Actual is then nil: stock
  # movements are booked per order, not per menu category, so there is no
  # honest "actual" for one category to compare with.
  class IngredientConsumptionService
    def initialize(start_date, end_date, category_id: nil)
      @start = start_date
      @end = end_date
      @category_id = category_id
    end

    def call
      range = @start.beginning_of_day..@end.end_of_day
      completed_orders = Order.where(status: "completed").on_business_days(@start, @end)
      lines = OrderItem.where(order_id: completed_orders.select(:id))
      if @category_id
        lines = lines.where(menu_item_id: MenuItem.where(category_id: @category_id).select(:id))
        completed_orders = completed_orders.where(id: lines.select(:order_id))
      end
      # The item recipes plus the recipes of the modifiers chosen on each line —
      # what stock deduction draws down, so neither shows up as unexplained variance.
      usage = ConsumptionByCombo.new(lines).quantity_by_ingredient

      ingredients = Ingredient.active.stocked.includes(:unit_ref, :count_unit_ref, ingredient_units: :unit_ref)
      ingredients = ingredients.where(id: usage.keys) if @category_id
      rows = ingredients.map do |ingredient|
        theoretical = usage.fetch(ingredient.id, 0).to_d
        if @category_id
          next { ingredient: ingredient, theoretical: theoretical, actual: nil, variance: nil, variance_pct: nil }
        end

        actual = ingredient.stock_adjustments
          .where(adjustment_type: "consumption", created_at: range)
          # Netted, not ABS: a voided completed order puts its stock back as a
          # positive consumption row, and that must cancel the draw-down.
          .sum("-quantity_delta")
          .to_d
        variance = actual - theoretical
        variance_pct = theoretical.positive? ? ((variance / theoretical) * 100).round(1) : 0

        {
          ingredient: ingredient,
          theoretical: theoretical,
          actual: actual,
          variance: variance,
          variance_pct: variance_pct
        }
      end

      {
        rows: rows,
        completed_orders_count: completed_orders.count,
        total_theoretical: rows.sum { |r| r[:theoretical] },
        total_actual: (rows.sum { |r| r[:actual] } unless @category_id)
      }
    end
  end
end
