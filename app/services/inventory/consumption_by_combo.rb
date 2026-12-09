# frozen_string_literal: true

module Inventory
  # Consumption and recipe cost over many order lines, for the reports. Lines
  # are grouped by what decides their recipe — the menu item and the modifiers
  # chosen on it — so LineConsumption runs once per distinct combination, not
  # once per line. Combo lines (no menu_item_id) carry no recipe and are
  # skipped, as stock deduction skips them.
  class ConsumptionByCombo
    # key_sql (optional): one more SQL expression to split the combinations
    # by, e.g. "orders.business_date" (the lines must then join orders). Read
    # the split with #cost_cents_by_key.
    def initialize(order_items, key_sql: nil)
      @order_items = order_items
      @key_sql = key_sql
    end

    # { key => cents } — recipe cost per value of key_sql (e.g. per business day).
    def cost_cents_by_key
      combos.each_with_object(Hash.new(0)) do |(menu_item_id, modifier_ids, units, key), totals|
        totals[key] += (lines_for(menu_item_id, modifier_ids).sum(&:cost_cents) * units).round
      end
    end

    # [[menu_item_id, [modifier_id, ...], cents], ...] — the recipe cost of each
    # combination sold, for splitting an item's cost by the choices on it.
    def cost_cents_by_combo
      combos.map do |menu_item_id, modifier_ids, units, _key|
        [menu_item_id, modifier_ids, (lines_for(menu_item_id, modifier_ids).sum(&:cost_cents) * units).round]
      end
    end

    # { menu_item_id => cents } — what the lines cost in ingredients at standard cost.
    def cost_cents_by_menu_item
      combos.each_with_object(Hash.new(0)) do |(menu_item_id, modifier_ids, units), totals|
        per_unit = lines_for(menu_item_id, modifier_ids).sum(&:cost_cents)
        totals[menu_item_id] += (per_unit * units).round
      end
    end

    # { menu_item_id => cents } like #cost_cents_by_menu_item, but pricing each
    # ingredient at +costs+ ({ ingredient_id => cents per base unit }) where
    # given, else at its standard cost. For previewing a cost change.
    def cost_cents_by_menu_item_at(costs)
      combos.each_with_object(Hash.new(0)) do |(menu_item_id, modifier_ids, units), totals|
        per_unit = lines_for(menu_item_id, modifier_ids).sum do |line|
          (line.base_quantity * costs.fetch(line.ingredient.id) { line.ingredient.cost_per_unit_cents }.to_d).round
        end
        totals[menu_item_id] += (per_unit * units).round
      end
    end

    # { menu_item_id => { ingredient => cents } } — where each item's recipe cost
    # comes from. Rounded per line rather than per unit, so a total can be a
    # few piasters off cost_cents_by_menu_item: read it for shares, not totals.
    def cost_cents_by_menu_item_and_ingredient
      combos.each_with_object(Hash.new { |h, k| h[k] = Hash.new(0) }) do |(menu_item_id, modifier_ids, units), totals|
        lines_for(menu_item_id, modifier_ids).each do |line|
          totals[menu_item_id][line.ingredient] += line.cost_cents * units
        end
      end
    end

    # { ingredient_id => base quantity } — what the lines should have used.
    def quantity_by_ingredient
      combos.each_with_object(Hash.new(0)) do |(menu_item_id, modifier_ids, units), totals|
        lines_for(menu_item_id, modifier_ids).each do |line|
          totals[line.ingredient.id] += line.base_quantity * units
        end
      end
    end

    private

    # [[menu_item_id, [modifier_id, ...], units, key], ...] — one row per distinct
    # combination (and key_sql value; key is nil without one). A modifier chosen twice on a line appears twice, so it counts twice.
    def combos
      @combos ||= begin
        per_line = @order_items.unscope(:order, :select)
          .where.not(menu_item_id: nil)
          .select(
            "order_items.menu_item_id",
            "order_items.quantity",
            # One entry per piece a choice got (quantity), the same as
            # OrderItem#consumption_modifiers.
            "ARRAY(SELECT oim.modifier_id FROM order_item_modifiers oim " \
            "CROSS JOIN generate_series(1, oim.quantity) " \
            "WHERE oim.order_item_id = order_items.id ORDER BY oim.modifier_id) AS modifier_ids",
            "#{@key_sql || 'NULL'} AS split_key"
          )
        sql = "SELECT menu_item_id, modifier_ids, SUM(quantity), split_key FROM (#{per_line.to_sql}) lines " \
              "GROUP BY menu_item_id, modifier_ids, split_key"
        rows = OrderItem.connection.select_all(sql).cast_values
        rows.map do |menu_item_id, modifier_ids, units, key|
          [menu_item_id, decode_array(modifier_ids), units.to_d, key]
        end
      end
    end

    def lines_for(menu_item_id, modifier_ids)
      @lines ||= {}
      @lines[[menu_item_id, modifier_ids]] ||= LineConsumption.call(
        menu_item: menu_items.fetch(menu_item_id),
        modifiers: modifier_ids.map { |id| modifiers.fetch(id) }
      )
    end

    # Not scoped to what is on sale now: a line sold earlier still cost what it cost.
    def menu_items
      @menu_items ||= MenuItem
        .where(id: combos.map(&:first).uniq)
        .includes(:menu_item_modifier_groups,
          recipes: [:unit_ref, { ingredient: :ingredient_units }],
          combination_recipes: { lines: [:unit_ref, { ingredient: :ingredient_units }] })
        .index_by(&:id)
    end

    def modifiers
      @modifiers ||= Modifier
        .where(id: combos.flat_map { |combo| combo[1] }.uniq)
        .includes(modifier_recipes: [:unit_ref, { ingredient: :ingredient_units }])
        .index_by(&:id)
    end

    def decode_array(value)
      return value if value.is_a?(Array)

      PG::TextDecoder::Array.new.decode(value)
    end
  end
end
