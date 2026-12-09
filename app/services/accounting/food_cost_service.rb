# frozen_string_literal: true

module Accounting
  # Food cost per menu item and overall, for the accounting dashboard and the
  # usage report. Counted the same way as the Food cost page
  # (FoodCostReviewService) so the three never quote different numbers:
  #
  # - sales are each line's price plus chosen modifiers, minus the promo booked
  #   on that line; order-wide discounts belong to no item and are left out
  # - cost is each line's recipe at standard cost, modifier recipes included
  #   (Inventory::ConsumptionByCombo)
  # - every item sold is listed, whether or not it is on sale today
  # - the overall % is over items with a recipe only: an item with no recipe
  #   would count its sales at zero cost and pull the % down
  # - category_id (optional) keeps only the lines of that menu category
  class FoodCostService
    def initialize(start_date, end_date, category_id: nil)
      @start = start_date
      @end = end_date
      @category_id = category_id
    end

    # Net revenue of one line: price plus choices, minus its promo.
    NET_LINE_REVENUE = "#{RevenueCalculator::ORDER_ITEM_LINE_REVENUE} - #{RevenueCalculator::ORDER_ITEM_PROMO_DISCOUNT}"

    # The order lines counted, joined to orders (so a chart can bucket them by
    # business day).
    def lines
      scope = OrderItem.joins(:order).merge(Order.completed.on_business_days(@start, @end))
        .where.not(menu_item_id: nil)
      @category_id ? scope.where(menu_item_id: MenuItem.where(category_id: @category_id).select(:id)) : scope
    end

    def call
      lines = self.lines
      recipe_cost = ::Inventory::ConsumptionByCombo.new(lines).cost_cents_by_menu_item
      sales = lines.group(:menu_item_id)
        .pluck(:menu_item_id, Arel.sql("SUM(order_items.quantity)"), Arel.sql("SUM(#{NET_LINE_REVENUE})"))
      menu_items = MenuItem.where(id: sales.map(&:first)).index_by(&:id)

      items = sales.filter_map do |menu_item_id, units, revenue|
        item = menu_items[menu_item_id]
        next if item.nil? || units.to_i.zero?

        revenue_cents = revenue.to_i
        cost_cents = recipe_cost.fetch(menu_item_id, 0).to_i
        {
          item: item,
          units_sold: units.to_i,
          revenue_cents: revenue_cents,
          cost_cents: cost_cents,
          food_cost_pct: revenue_cents.positive? ? (cost_cents.to_f / revenue_cents * 100).round(1) : 0
        }
      end

      total_cost = items.sum { |i| i[:cost_cents] }
      costed_revenue = items.select { |i| i[:cost_cents].positive? }.sum { |i| i[:revenue_cents] }
      {
        items: items.sort_by { |i| -i[:revenue_cents] },
        overall_food_cost_pct: costed_revenue.positive? ? (total_cost.to_f / costed_revenue * 100).round(1) : 0,
        total_revenue_cents: items.sum { |i| i[:revenue_cents] },
        costed_revenue_cents: costed_revenue,
        total_cost_cents: total_cost
      }
    end
  end
end
