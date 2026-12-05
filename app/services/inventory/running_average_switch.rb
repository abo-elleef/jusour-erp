# frozen_string_literal: true

module Inventory
  # Step 6 of moving ingredient cost to a running weighted average: the preview
  # and the switch-over.
  #
  # The preview puts each ingredient's typed cost beside its running average
  # (Inventory::RunningAverageCost) and reprices the last DAYS of sales at the
  # averages, so the owner sees what the switch does to stock value and food
  # cost before pressing it. Only active ingredients with an average above zero
  # switch; the rest keep their typed cost (inactive ones for good, the others
  # until their first priced receipt).
  #
  # .switch_on! copies every such average into cost_per_unit_cents and turns
  # CompanySetting#ingredient_cost_from_average on: from then receipts move the
  # cost (RunningAverageCost.record!), the cost field locks
  # (Ingredient#cost_locked?) and the nightly manufactured-cost sync stands
  # down (SyncManufacturedCostService). .switch_off! only stops that: every
  # cost keeps its value and is typed again.
  class RunningAverageSwitch
    DAYS = 30
    FAR_PCT = 50

    IngredientRow = Data.define(:ingredient, :typed_cents, :average_cents, :on_hand, :in_recipes) do
      # nil when the typed cost is zero: any average is "infinitely" more.
      def change_pct = typed_cents.positive? ? ((average_cents - typed_cents) / typed_cents * 100).round.to_i : nil
      def far? = change_pct.nil? || change_pct.abs > FAR_PCT
      def value_change_cents = ([on_hand, 0].max * (average_cents - typed_cents)).round.to_i
    end

    ItemRow = Data.define(:menu_item, :units, :sales_cents, :cost_now_cents, :cost_after_cents) do
      def pct_now = pct(cost_now_cents)
      def pct_after = pct(cost_after_cents)
      def change_cents = cost_after_cents - cost_now_cents
      def unit_cost_now_cents = units.positive? ? (cost_now_cents.to_d / units).round.to_i : 0
      def unit_cost_after_cents = units.positive? ? (cost_after_cents.to_d / units).round.to_i : 0

      private

      def pct(cost) = sales_cents.positive? ? (100.0 * cost / sales_cents).round(1) : 0.0
    end

    Result = Data.define(:ingredients, :items, :following_count, :start_date, :end_date) do
      def value_change_cents = ingredients.sum(&:value_change_cents)
      def sales_cents = items.sum(&:sales_cents)
      def cost_now_cents = items.sum(&:cost_now_cents)
      def cost_after_cents = items.sum(&:cost_after_cents)
      def pct_now = sales_cents.positive? ? (100.0 * cost_now_cents / sales_cents).round(1) : 0.0
      def pct_after = sales_cents.positive? ? (100.0 * cost_after_cents / sales_cents).round(1) : 0.0
    end

    def self.preview(end_date: Date.yesterday)
      new.preview(end_date: end_date)
    end

    def self.switch_on!
      new.switch_on!
    end

    def self.switch_off!
      setting = CompanySetting.current_or_initialize
      setting.update!(ingredient_cost_from_average: false, ingredient_cost_from_average_at: nil)
    end

    def preview(end_date:)
      start_date = end_date - (DAYS - 1)
      following = Ingredient.active.where("average_cost_cents > 0").to_a
      averages = following.to_h { |ing| [ing.id, UnitCost.round(ing.average_cost_cents)] }

      Result.new(
        ingredients: ingredient_rows(following, averages),
        items: item_rows(start_date, end_date, averages),
        following_count: following.size,
        start_date: start_date,
        end_date: end_date
      )
    end

    # Saved one by one (not update_all) so each cost change lands in the
    # ingredient's history. Validations are skipped: a cost copy must not fail
    # on an unrelated problem elsewhere on the ingredient.
    def switch_on!
      ActiveRecord::Base.transaction do
        Ingredient.active.where("average_cost_cents > 0").find_each do |ingredient|
          average = UnitCost.round(ingredient.average_cost_cents)
          next if average == UnitCost.round(ingredient.cost_per_unit_cents)

          ingredient.cost_per_unit_cents = average
          ingredient.save!(validate: false)
        end
        CompanySetting.current_or_initialize
          .update!(ingredient_cost_from_average: true, ingredient_cost_from_average_at: Time.current)
      end
    end

    private

    def ingredient_rows(following, averages)
      used = recipe_ingredient_ids
      following.filter_map do |ing|
        typed = UnitCost.round(ing.cost_per_unit_cents)
        next if typed == averages[ing.id]

        IngredientRow.new(ingredient: ing, typed_cents: typed, average_cents: averages[ing.id],
                          on_hand: ing.quantity_on_hand.to_d, in_recipes: used.include?(ing.id))
      end.sort_by { |row| [row.change_pct ? -row.change_pct.abs : -Float::INFINITY, row.ingredient.name.to_s] }
    end

    def item_rows(start_date, end_date, averages)
      order_items = OrderItem.where(order_id: Order.completed.on_business_days(start_date, end_date).select(:id))
        .where.not(menu_item_id: nil)
      consumption = ConsumptionByCombo.new(order_items)
      now = consumption.cost_cents_by_menu_item
      after = consumption.cost_cents_by_menu_item_at(averages)
      sales = sales_by_item(order_items)
      items = MenuItem.where(id: sales.keys).index_by(&:id)

      sales.filter_map do |menu_item_id, (units, sales_cents)|
        item = items[menu_item_id] or next
        ItemRow.new(menu_item: item, units: units.to_d, sales_cents: sales_cents.to_i,
                    cost_now_cents: now[menu_item_id].to_i, cost_after_cents: after[menu_item_id].to_i)
      end.reject { |row| row.change_cents.zero? }.sort_by { |row| [-row.change_cents.abs, row.menu_item.name.to_s] }
    end

    # { menu_item_id => [units, net sales cents] }, net as the food cost page counts it.
    def sales_by_item(order_items)
      net = "#{::Accounting::RevenueCalculator::ORDER_ITEM_LINE_REVENUE} - #{::Accounting::RevenueCalculator::ORDER_ITEM_PROMO_DISCOUNT}"
      order_items.joins(:order).group("order_items.menu_item_id")
        .pluck("order_items.menu_item_id", Arel.sql("SUM(order_items.quantity)"), Arel.sql("SUM(#{net})"))
        .to_h { |id, units, cents| [id, [units, cents]] }
    end

    def recipe_ingredient_ids
      (Recipe.distinct.pluck(:ingredient_id) + ModifierRecipe.distinct.pluck(:ingredient_id)).to_set
    end
  end
end
