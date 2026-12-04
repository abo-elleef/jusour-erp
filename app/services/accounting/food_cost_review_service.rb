# frozen_string_literal: true

module Accounting
  # Food cost per menu item, measured against each branch's target
  # (Location#food_cost_target_pct), with a plain reason and action for every
  # item that needs a look.
  #
  # Sales are net of the promo booked on the line, the same as Menu engineering;
  # order-wide discounts belong to no item and are left out. Cost is the recipe
  # at standard cost, modifier recipes and the recipe matrix included
  # (Inventory::ConsumptionByCombo).
  #
  # The target is per branch, and an item sells in several branches at
  # different prices, so the "target cost" is worked out branch by branch:
  # each branch's sales × that branch's target. Summed, it gives the item's
  # target over whatever branches are in the filter, and its target % is
  # target cost ÷ sales — the sales-weighted target. "Above target" is the
  # money: cost − target cost. Ranking by it, not by %, puts the item that
  # costs the business most first.
  #
  # Recommendations are rules an accountant can check, never a score:
  #   no_recipe     sold with no recipe cost — its food cost is unknown, not 0%
  #   missing_cost  a recipe ingredient has no standard cost
  #   stale_cost    a hand-kept standard cost is more than STALE_COST_PCT away
  #                 from the last invoice — fix the number before the recipe
  #   promo         within target at list price, over it after promos
  #   portion       one ingredient is at least MAIN_INGREDIENT_PCT of the cost
  #   reprice       popular (Star / Plowhorse): the price that hits the target
  #   rework        unpopular and low margin (Dog): rework it or take it off
  # Only over-target items get promo / portion / reprice / rework; the cost
  # data checks apply to every item, since a stale cost can hide a problem too.
  class FoodCostReviewService
    STALE_COST_PCT = 10
    MAIN_INGREDIENT_PCT = 50
    SORTS = %w[name category units sales cost food_cost_pct target_pct gap over].freeze
    STATUSES = %w[over no_recipe within].freeze

    Recommendation = Data.define(:kind, :details)
    IngredientCost = Data.define(:ingredient, :standard_cents, :invoice_cents, :diff_pct)

    Row = Struct.new(:menu_item, :units, :sales_cents, :list_sales_cents, :cost_cents, :target_cost_cents,
                     :klass, :main_ingredient, :main_ingredient_pct, :stale_costs, :missing_costs,
                     :recommendations, keyword_init: true) do
      def costed? = cost_cents.positive?
      def food_cost_pct = pct(cost_cents, sales_cents)
      def list_food_cost_pct = pct(cost_cents, list_sales_cents)
      def target_pct = pct(target_cost_cents, sales_cents)
      def gap_pts = costed? && sales_cents.positive? ? (food_cost_pct - target_pct).round(1) : nil
      def over_cents = costed? ? cost_cents - target_cost_cents : 0
      def over? = costed? && over_cents.positive?
      def avg_price_cents = units.positive? ? (sales_cents.to_d / units).round : 0
      def unit_cost_cents = units.positive? ? (cost_cents.to_d / units).round : 0

      # The price, after promos, at which this item's cost would sit on target,
      # rounded up to a whole pound so it is a price someone could set.
      def target_price_cents
        return nil unless costed? && target_pct.positive?

        ((unit_cost_cents * 100 / target_pct) / 100.0).ceil * 100
      end

      def status
        return "no_recipe" unless costed?

        over? ? "over" : "within"
      end

      def needs_review? = status != "within" || missing_costs.any?

      private

      def pct(part, whole) = whole.positive? ? (100.0 * part / whole).round(1) : 0.0
    end

    # One stale standard cost, with what rides on it: the items in the filter
    # that use it and what it cost them over the range at standard cost.
    CostCheck = Struct.new(:cost, :menu_items, :period_cost_cents, keyword_init: true)

    # totals cover every item in the filter (the headline); shown_totals only the
    # rows the status chip leaves in the table (its total row).
    Result = Struct.new(:rows, :review_rows, :cost_checks, :counts, :totals, :shown_totals, keyword_init: true)

    def initialize(start_date, end_date, location_id: nil, category_id: nil)
      @start = start_date
      @end = end_date
      @location_id = location_id
      @category_id = category_id
    end

    def call(sort: "over", direction: "desc", status: nil)
      rows = build_rows
      counts = STATUSES.index_with { |s| rows.count { |r| r.status == s } }
      shown = status ? rows.select { |r| r.status == status } : rows

      Result.new(
        rows: sort_rows(shown, sort, direction),
        review_rows: rows.select(&:needs_review?).sort_by { |r| [r.status == "no_recipe" ? 1 : 0, -r.over_cents, -r.sales_cents] },
        cost_checks: cost_checks(rows),
        counts: counts,
        totals: totals_for(rows),
        shown_totals: totals_for(shown)
      )
    end

    private

    def build_rows
      sales = sales_by_branch_and_item
      return [] if sales.empty?

      targets = Location.where(id: sales.map(&:first).uniq).pluck(:id, :food_cost_target_pct).to_h
      items = MenuItem.where(id: sales.map(&:second).uniq).includes(:category).index_by(&:id)
      consumption = ::Inventory::ConsumptionByCombo.new(order_items)
      cost = consumption.cost_cents_by_menu_item
      @breakdown = breakdown = consumption.cost_cents_by_menu_item_and_ingredient
      klasses = engineering_classes
      invoice_costs = last_invoice_costs(breakdown.values.flat_map(&:keys).uniq)

      rows = {}
      sales.each do |location_id, menu_item_id, units, net_cents, list_cents|
        item = items[menu_item_id] or next
        row = rows[menu_item_id] ||= Row.new(menu_item: item, units: 0, sales_cents: 0, list_sales_cents: 0,
                                             cost_cents: cost.fetch(menu_item_id, 0).to_i, target_cost_cents: 0)
        row.units += units.to_i
        row.sales_cents += net_cents.to_i
        row.list_sales_cents += list_cents.to_i
        row.target_cost_cents += (net_cents.to_d * targets.fetch(location_id, Location::DEFAULT_FOOD_COST_TARGET_PCT) / 100)
      end

      rows.each_value do |row|
        row.target_cost_cents = row.target_cost_cents.round.to_i
        row.klass = klasses[row.menu_item.id]
        describe_ingredients(row, breakdown.fetch(row.menu_item.id, {}), invoice_costs)
        row.recommendations = recommend(row)
      end
      rows.values.reject { |row| row.units.zero? }
    end

    def describe_ingredients(row, by_ingredient, invoice_costs)
      total = by_ingredient.values.sum
      main, main_cents = by_ingredient.max_by { |_, cents| cents }
      if main && total.positive?
        row.main_ingredient = main
        row.main_ingredient_pct = (100.0 * main_cents / total).round
      end
      row.missing_costs = by_ingredient.keys.select { |ing| ing.cost_per_unit_cents.to_d.zero? }.sort_by(&:name)
      row.stale_costs = by_ingredient.keys.filter_map { |ing| stale_cost(ing, invoice_costs[ing]) }
        .sort_by { |c| -c.diff_pct.abs }
    end

    def stale_cost(ingredient, invoice)
      return nil if invoice.nil? || ingredient.cost_source != "manual"

      standard = ingredient.cost_per_unit_cents.to_d
      return nil unless standard.positive?

      diff = (100 * (invoice.unit_cost_cents.to_d - standard) / standard).round
      return nil if diff.abs <= STALE_COST_PCT

      IngredientCost.new(ingredient: ingredient, standard_cents: standard, invoice_cents: invoice.unit_cost_cents.to_d,
                         diff_pct: diff.to_i)
    end

    # Every stale cost once, biggest money first, so a cost used across the menu
    # is one line to fix rather than a warning on every item.
    def cost_checks(rows)
      checks = {}
      rows.each do |row|
        row.stale_costs.each do |cost|
          check = checks[cost.ingredient.id] ||= CostCheck.new(cost: cost, menu_items: [], period_cost_cents: 0)
          check.menu_items << row.menu_item
          check.period_cost_cents += @breakdown.dig(row.menu_item.id, cost.ingredient).to_d
        end
      end
      checks.values.each { |c| c.period_cost_cents = c.period_cost_cents.round.to_i }
        .sort_by { |c| -(c.period_cost_cents * c.cost.diff_pct.abs) }
    end

    def recommend(row)
      recs = []
      return [Recommendation.new(kind: "no_recipe", details: {})] unless row.costed?

      recs << Recommendation.new(kind: "missing_cost", details: { ingredients: row.missing_costs }) if row.missing_costs.any?
      recs << Recommendation.new(kind: "stale_cost", details: { costs: row.stale_costs }) if row.stale_costs.any?
      return recs unless row.over?

      if row.list_sales_cents > row.sales_cents && row.list_food_cost_pct <= row.target_pct
        recs << Recommendation.new(kind: "promo", details: { list_pct: row.list_food_cost_pct })
      end
      if row.main_ingredient && row.main_ingredient_pct >= MAIN_INGREDIENT_PCT
        recs << Recommendation.new(kind: "portion", details: { ingredient: row.main_ingredient, share_pct: row.main_ingredient_pct })
      end
      case row.klass
      when "star", "plowhorse"
        recs << Recommendation.new(kind: "reprice", details: { price_cents: row.target_price_cents, current_cents: row.avg_price_cents })
      when "dog"
        recs << Recommendation.new(kind: "rework", details: {})
      end
      recs
    end

    # [[location_id, menu_item_id, units, net sales, list sales], ...]
    def sales_by_branch_and_item
      net = "#{RevenueCalculator::ORDER_ITEM_LINE_REVENUE} - #{RevenueCalculator::ORDER_ITEM_PROMO_DISCOUNT}"
      order_items.joins(:order).group("orders.location_id", "order_items.menu_item_id").pluck(
        "orders.location_id", "order_items.menu_item_id",
        Arel.sql("SUM(order_items.quantity)"),
        Arel.sql("SUM(#{net})"),
        Arel.sql("SUM(#{RevenueCalculator::ORDER_ITEM_LINE_REVENUE})")
      )
    end

    def order_items
      @order_items ||= begin
        orders = Order.completed.on_business_days(@start, @end)
        orders = orders.where(location_id: @location_id) if @location_id
        scope = OrderItem.where(order_id: orders.select(:id)).where.not(menu_item_id: nil)
        scope = scope.where(menu_item_id: MenuItem.where(category_id: @category_id).select(:id)) if @category_id
        scope
      end
    end

    # Star / Plowhorse / Puzzle / Dog over the same filter, so the advice agrees
    # with the Menu engineering report.
    def engineering_classes
      MenuEngineeringService.new(@start, @end, location_id: @location_id, category_id: @category_id)
        .call.rows.to_h { |r| [r.menu_item_id, r.klass] }
    end

    def last_invoice_costs(ingredients)
      ::Inventory::IngredientLastInvoiceCost.batch_call(ingredients.select { |ing| ing.cost_source == "manual" })
    end

    def totals_for(rows)
      sales = rows.sum(&:sales_cents)
      cost = rows.sum(&:cost_cents)
      costed_sales = rows.select(&:costed?).sum(&:sales_cents)
      target_cost = rows.select(&:costed?).sum(&:target_cost_cents)
      {
        sales_cents: sales,
        cost_cents: cost,
        # Over items with a recipe only: an item with no recipe would count its
        # sales at zero cost and pull the % down. Those sales are shown apart.
        food_cost_pct: costed_sales.positive? ? (100.0 * cost / costed_sales).round(1) : 0.0,
        target_pct: costed_sales.positive? ? (100.0 * target_cost / costed_sales).round(1) : 0.0,
        over_cents: rows.select(&:over?).sum(&:over_cents),
        uncosted_sales_cents: sales - costed_sales
      }
    end

    SORT_VALUES = {
      "name" => ->(r) { r.menu_item.name.to_s.downcase },
      "category" => ->(r) { [r.menu_item.category&.name.to_s.downcase, r.menu_item.name.to_s.downcase] },
      "units" => :units.to_proc,
      "sales" => :sales_cents.to_proc,
      "cost" => :cost_cents.to_proc,
      "food_cost_pct" => :food_cost_pct.to_proc,
      "target_pct" => :target_pct.to_proc,
      "gap" => ->(r) { r.gap_pts || -Float::INFINITY },
      "over" => :over_cents.to_proc
    }.freeze
    private_constant :SORT_VALUES

    def sort_rows(rows, sort, direction)
      key = SORT_VALUES.fetch(SORTS.include?(sort) ? sort : "over")
      sorted = rows.sort_by { |r| [key.call(r), r.menu_item.name.to_s] }
      direction == "asc" ? sorted : sorted.reverse
    end
  end
end
