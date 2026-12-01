# frozen_string_literal: true

module Inventory
  # Where one ingredient went: its theoretical use (recipe × units sold on
  # completed orders) broken down by the menu items and modifier choices that
  # used it, by business day, and by weekday × hour. The per-unit quantity comes
  # from LineConsumption, the same source as stock deduction, daily COGS and the
  # Sales & consumption report, so the total here matches that report's
  # theoretical figure for the same days and branches.
  #
  # Orders are placed as everywhere else in the sales reports: the day is the
  # order's branch business_date, the hour is when it was placed (app time zone).
  #
  # location_id: one branch, nil = all. hours: clock hours to keep (an hour
  # window), nil = the whole day. Combo lines carry no recipe and are skipped,
  # as stock deduction skips them. Manufactured ingredients stop at themselves:
  # a recipe that uses cooked rice counts cooked rice, not the raw rice behind it.
  class IngredientUsageService
    def initialize(ingredient, start_date, end_date, location_id: nil, hours: nil)
      @ingredient = ingredient
      @start_date = start_date.to_date
      @end_date = end_date.to_date
      @location_id = location_id
      @hours = hours
    end

    def call
      rows = used_rows
      {
        total_quantity: rows.sum { |r| r[:quantity] },
        total_cost_cents: rows.sum { |r| r[:cost_cents] },
        units_sold: rows.sum { |r| r[:units] },
        sources: sources(rows),
        by_day: by_day(rows),
        by_weekday_hour: by_weekday_hour(rows),
        # Stock really drawn down, for the variance. Only for the whole day: a
        # deduction row carries its own time, not the order's placed hour.
        actual_quantity: @hours ? nil : actual_quantity
      }
    end

    private

    # One row per (menu item, chosen modifiers, business day, hour) whose line
    # uses the ingredient, with its units and what they used.
    def used_rows
      groups.filter_map do |menu_item_id, modifier_ids, date, hour, units|
        line = per_unit(menu_item_id, modifier_ids)
        next if line[:quantity].zero?

        { menu_item_id: menu_item_id, label_key: line[:label_key], date: date, hour: hour, units: units,
          quantity: line[:quantity] * units, cost_cents: line[:cost_cents] * units, per_unit: line[:quantity] }
      end
    end

    def groups
      @groups ||= begin
        zone = OrderItem.connection.quote(Time.zone.tzinfo.identifier)
        hour = "EXTRACT(HOUR FROM (orders.placed_at AT TIME ZONE 'UTC') AT TIME ZONE #{zone})::int"
        scope = OrderItem.joins(:order)
          .where(order_id: orders.select(:id))
          .where.not(menu_item_id: nil)
        scope = scope.where("#{hour} IN (?)", @hours) if @hours
        per_line = scope.unscope(:order, :select).select(
          "order_items.menu_item_id",
          "order_items.quantity",
          "orders.business_date",
          "#{hour} AS hour",
          # One entry per piece a choice got, as OrderItem#consumption_modifiers.
          "ARRAY(SELECT oim.modifier_id FROM order_item_modifiers oim " \
          "CROSS JOIN generate_series(1, oim.quantity) " \
          "WHERE oim.order_item_id = order_items.id ORDER BY oim.modifier_id) AS modifier_ids"
        )
        sql = "SELECT menu_item_id, modifier_ids, business_date, hour, SUM(quantity) FROM (#{per_line.to_sql}) lines " \
              "GROUP BY menu_item_id, modifier_ids, business_date, hour"
        OrderItem.connection.select_rows(sql).map do |menu_item_id, modifier_ids, date, h, units|
          [menu_item_id, decode_array(modifier_ids), date.to_date, h.to_i, units.to_d]
        end
      end
    end

    def orders
      scope = Order.where(status: "completed").on_business_days(@start_date, @end_date).where.not(placed_at: nil)
      @location_id ? scope.where(location_id: @location_id) : scope
    end

    # What one unit of this line uses of the ingredient, and the choices that
    # decide it: the item's recipe-matrix choices plus any choice whose own
    # recipe uses the ingredient. Other choices (no onion, extra sauce) don't
    # change this ingredient, so they don't split the row.
    def per_unit(menu_item_id, modifier_ids)
      @per_unit ||= {}
      @per_unit[[menu_item_id, modifier_ids]] ||= begin
        menu_item = menu_items.fetch(menu_item_id)
        chosen = modifier_ids.map { |id| modifiers.fetch(id) }
        mine = LineConsumption.call(menu_item: menu_item, modifiers: chosen).select { |l| l.ingredient.id == @ingredient.id }
        matrix_groups = menu_item.menu_item_modifier_groups.select(&:recipe_matrix).map(&:modifier_group_id)
        deciding = chosen.select do |m|
          matrix_groups.include?(m.modifier_group_id) || m.modifier_recipes.any? { |r| r.ingredient_id == @ingredient.id }
        end
        { quantity: mine.sum(&:base_quantity).to_d, cost_cents: mine.sum(&:cost_cents),
          # A split choice appears once per piece; label it "حار ×4", not four times.
          label_key: [menu_item_id, deciding.map(&:name).tally.map { |name, n| n > 1 ? "#{name} ×#{n}" : name }.sort] }
      end
    end

    # Menu items most used first, each with its choice rows (the same item
    # with the same deciding choices folded into one row).
    def sources(rows)
      total = rows.sum { |r| r[:quantity] }
      rows.group_by { |r| r[:menu_item_id] }.map do |menu_item_id, item_rows|
        choices = item_rows.group_by { |r| r[:label_key].last }.map do |names, choice_rows|
          units = choice_rows.sum { |r| r[:units] }
          quantity = choice_rows.sum { |r| r[:quantity] }
          { names: names, units: units, quantity: quantity, per_unit: units.positive? ? quantity / units : 0,
            cost_cents: choice_rows.sum { |r| r[:cost_cents] } }
        end.sort_by { |c| -c[:quantity] }
        quantity = item_rows.sum { |r| r[:quantity] }
        { menu_item: menu_items.fetch(menu_item_id), units: item_rows.sum { |r| r[:units] }, quantity: quantity,
          cost_cents: item_rows.sum { |r| r[:cost_cents] },
          share_percent: total.positive? ? (quantity * 100 / total).round(1) : 0, choices: choices }
      end.sort_by { |s| -s[:quantity] }
    end

    # Every day of the range, zero when nothing used it.
    def by_day(rows)
      sums = rows.group_by { |r| r[:date] }.transform_values { |rs| rs.sum { |r| r[:quantity] } }
      (@start_date..@end_date).index_with { |date| sums.fetch(date, 0) }
    end

    # { [wday, hour] => quantity }, wday as Date#wday of the business day.
    def by_weekday_hour(rows)
      rows.group_by { |r| [r[:date].wday, r[:hour]] }.transform_values { |rs| rs.sum { |r| r[:quantity] } }
    end

    # Consumption rows netted (a voided order's restock cancels its draw-down),
    # each on its order's business day like the theoretical figure, so an order
    # completed after midnight (or at a late shift close) still lands on its day.
    def actual_quantity
      scope = @ingredient.stock_adjustments.where(adjustment_type: "consumption")
        .on_business_days(@start_date, @end_date)
      scope = scope.where(location_id: @location_id) if @location_id
      scope.sum("-quantity_delta").to_d
    end

    # Not scoped to what is on sale now: a line sold earlier still used what it used.
    def menu_items
      @menu_items ||= MenuItem
        .where(id: groups.map(&:first).uniq)
        .includes(:menu_item_modifier_groups,
          recipes: [:unit_ref, { ingredient: :ingredient_units }],
          combination_recipes: { lines: [:unit_ref, { ingredient: :ingredient_units }] })
        .index_by(&:id)
    end

    def modifiers
      @modifiers ||= Modifier
        .where(id: groups.flat_map { |g| g[1] }.uniq)
        .includes(modifier_recipes: [:unit_ref, { ingredient: :ingredient_units }])
        .index_by(&:id)
    end

    def decode_array(value)
      return value if value.is_a?(Array)

      PG::TextDecoder::Array.new.decode(value.to_s)
    end
  end
end
