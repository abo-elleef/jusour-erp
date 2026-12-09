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
  # - category_id / menu_item_id (optional) keep only that category's or that
  #   item's lines
  class FoodCostService
    def initialize(start_date, end_date, category_id: nil, menu_item_id: nil)
      @start = start_date
      @end = end_date
      @category_id = category_id
      @menu_item_id = menu_item_id
    end

    # Net revenue of one line: price plus choices, minus its promo.
    NET_LINE_REVENUE = "#{RevenueCalculator::ORDER_ITEM_LINE_REVENUE} - #{RevenueCalculator::ORDER_ITEM_PROMO_DISCOUNT}"

    # The order lines counted, joined to orders (so a chart can bucket them by
    # business day).
    def lines
      scope = OrderItem.joins(:order).merge(Order.completed.on_business_days(@start, @end))
        .where.not(menu_item_id: nil)
      scope = scope.where(menu_item_id: MenuItem.where(category_id: @category_id).select(:id)) if @category_id
      scope = scope.where(menu_item_id: @menu_item_id) if @menu_item_id
      scope
    end

    def call
      lines = self.lines
      recipe_cost = ::Inventory::ConsumptionByCombo.new(lines).cost_cents_by_menu_item
      sales = lines.group(:menu_item_id)
        .pluck(:menu_item_id, Arel.sql("SUM(order_items.quantity)"), Arel.sql("SUM(#{NET_LINE_REVENUE})"))
      menu_items = MenuItem.where(id: sales.map(&:first)).index_by(&:id)

      @costed_item_ids = recipe_cost.select { |_, cents| cents.to_i.positive? }.keys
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

    # One row per business day with sales: orders, units, net revenue, recipe
    # cost and food cost %, counted like #call (the % over items with a recipe
    # only), so the days add up to the totals. Newest first. Call after #call.
    def by_day
      costed = @costed_item_ids.presence || [nil]
      costed_sql = OrderItem.sanitize_sql_array(["order_items.menu_item_id IN (?)", costed])
      rows = lines.group("orders.business_date").pluck(
        Arel.sql("orders.business_date"),
        Arel.sql("COUNT(DISTINCT orders.id)"),
        Arel.sql("SUM(order_items.quantity)"),
        Arel.sql("SUM(#{NET_LINE_REVENUE})"),
        Arel.sql("COALESCE(SUM(#{NET_LINE_REVENUE}) FILTER (WHERE #{costed_sql}), 0)")
      )
      cost = ::Inventory::ConsumptionByCombo.new(lines, key_sql: "orders.business_date").cost_cents_by_key
      rows.map do |date, orders, units, revenue, costed_revenue|
        cost_cents = cost.fetch(date, 0).to_i
        { business_date: date, orders_count: orders.to_i, units_sold: units.to_i, revenue_cents: revenue.to_i,
          cost_cents: cost_cents, food_cost_pct: pct(cost_cents, costed_revenue.to_i) }
      end.sort_by { |r| r[:business_date] }.reverse
    end

    # { menu_item_id => [{ name:, choices: [...] }, ...] } — each item's sales
    # split by the choices made on it, per modifier group. A choice's revenue
    # and cost are the whole lines it was sold on (so single vs double compare
    # on food cost %), and a "no choice" row takes the rest, so a single-choice
    # group adds up to its item row. Keyed by group and choice *name*, like the
    # Sales report, so a group copied per item reads as one. Call after #call.
    def choices(items)
      rows = lines.joins(order_item_modifiers: { modifier: :modifier_group })
        .group("order_items.menu_item_id", "modifier_groups.name", "order_item_modifiers.name", "order_item_modifiers.modifier_id")
        .pluck(
          Arel.sql("order_items.menu_item_id"), Arel.sql("modifier_groups.name"),
          Arel.sql("MIN(COALESCE(modifier_groups.position, 0))"),
          Arel.sql("order_item_modifiers.name"), Arel.sql("order_item_modifiers.modifier_id"),
          Arel.sql("SUM(order_items.quantity)"), Arel.sql("SUM(#{NET_LINE_REVENUE})")
        )
      return {} if rows.empty?

      # Cost of the lines each choice was on: every combination carrying it.
      choice_cost = Hash.new(0)
      ::Inventory::ConsumptionByCombo.new(lines).cost_cents_by_combo.each do |menu_item_id, modifier_ids, cents|
        modifier_ids.uniq.each { |id| choice_cost[[menu_item_id, id]] += cents }
      end
      by_item = items.index_by { |i| i[:item].id }

      rows.group_by(&:first).to_h do |menu_item_id, item_rows|
        item = by_item[menu_item_id]
        groups = item_rows.group_by { |r| r[1] }.map do |group_name, group_rows|
          list = group_rows.group_by { |r| r[3] }.map do |choice_name, choice_rows|
            units = choice_rows.sum { |r| r[5].to_i }
            revenue = choice_rows.sum { |r| r[6].to_i }
            cost = choice_rows.sum { |r| choice_cost[[menu_item_id, r[4]]] }.to_i
            { name: choice_name, units_sold: units, revenue_cents: revenue, cost_cents: cost, food_cost_pct: pct(cost, revenue) }
          end.sort_by { |c| [-c[:units_sold], -c[:revenue_cents], c[:name].to_s] }

          if item && (rest = item[:units_sold] - list.sum { |c| c[:units_sold] }).positive?
            revenue = item[:revenue_cents] - list.sum { |c| c[:revenue_cents] }
            cost = item[:cost_cents] - list.sum { |c| c[:cost_cents] }
            list << { name: I18n.t("accounting.sales_reports.no_choice"), units_sold: rest, revenue_cents: revenue,
                      cost_cents: cost, food_cost_pct: pct(cost, revenue), no_choice: true }
          end
          { name: group_name, position: group_rows.map { |r| r[2].to_i }.min, choices: list }
        end
        [menu_item_id, groups.sort_by { |g| [g[:position], g[:name].to_s] }]
      end
    end

    private

    def pct(cost_cents, revenue_cents)
      revenue_cents.positive? ? (cost_cents.to_f / revenue_cents * 100).round(1) : 0.0
    end
  end
end
