# frozen_string_literal: true

module Inventory
  # The running (moving) weighted average cost of an ingredient — المتوسط المرجح.
  #
  # It moves only when stock comes in:
  #
  #   new average = (on hand × average + received × price) ÷ (on hand + received)
  #
  # Using stock does not change it: what is left was bought at the same average.
  # It is kept in ingredients.average_cost_cents, one figure per ingredient
  # across every branch, like the typed cost it will replace.
  #
  # Step 2 (this file): the formula, and the starting point (#seed). The
  # average starts from the stock on hand: the value of the batches still
  # holding stock ÷ their quantity, after the batch price check (step 1) has
  # cleaned their prices. Nothing reads the average yet; step 3 moves it on
  # each receipt, step 6 makes it the cost.
  class RunningAverageCost
    # Where a seeded average came from:
    #   stock         the batches with stock
    #   last_invoice  no stock: the last invoice price
    #   kept          no stock and never invoiced: the average is left as it was
    #                 (nil until the ingredient first has stock)
    Seed = Struct.new(:ingredient, :previous_cents, :average_cents, :source, :on_hand, keyword_init: true) do
      def changed? = previous_cents != average_cents
    end

    # The next average after +quantity+ comes in at +unit_cost+.
    #
    # On hand at or below zero counts as nothing on hand: what was there is
    # gone (on hand may go negative — end-of-day manufacturing books usage
    # before the receipt), so the new stock sets the price on its own. With no
    # average yet, likewise.
    def self.next_average(average:, on_hand:, quantity:, unit_cost:)
      quantity = quantity.to_d
      unit_cost = unit_cost.to_d
      return UnitCost.round(average) unless quantity.positive?

      on_hand = [on_hand.to_d, 0].max
      return UnitCost.round(unit_cost) if average.nil? || on_hand.zero?

      UnitCost.round((on_hand * average.to_d + quantity * unit_cost) / (on_hand + quantity))
    end

    # Starting averages for +ingredients+ (default: every ingredient of the
    # current company). Writes nothing when +dry_run+; returns the Seeds.
    def self.seed(ingredients: nil, dry_run: false)
      new(ingredients || Ingredient.all.to_a).seed(dry_run: dry_run)
    end

    def initialize(ingredients)
      @ingredients = Array(ingredients)
    end

    def seed(dry_run:)
      return [] if @ingredients.empty?

      shelf = shelf_averages
      invoices = IngredientLastInvoiceCost.batch_call(@ingredients.reject { |ing| shelf.key?(ing.id) })
      now = Time.current

      @ingredients.map do |ingredient|
        previous = ingredient.average_cost_cents && UnitCost.round(ingredient.average_cost_cents)
        average, source, on_hand =
          if (stock = shelf[ingredient.id])
            [stock[:cents], "stock", stock[:quantity]]
          elsif (invoice = invoices[ingredient])
            [UnitCost.round(invoice.unit_cost_cents), "last_invoice", 0]
          else
            [previous, "kept", 0]
          end

        seed = Seed.new(ingredient: ingredient, previous_cents: previous, average_cents: average,
                        source: source, on_hand: on_hand)
        if !dry_run && seed.changed?
          ingredient.update_columns(average_cost_cents: average, average_cost_at: now)
        end
        seed
      end
    end

    private

    # { ingredient_id => { cents:, quantity: } } over the batches with stock,
    # every branch.
    def shelf_averages
      StockBatch.with_stock.where(ingredient_id: @ingredients.map(&:id))
        .group(:ingredient_id)
        .pluck(:ingredient_id, Arel.sql("SUM(quantity_remaining * cost_per_unit_cents)"), Arel.sql("SUM(quantity_remaining)"))
        .each_with_object({}) do |(id, value, quantity), memo|
          quantity = quantity.to_d
          next unless quantity.positive?

          memo[id] = { cents: UnitCost.round(value.to_d / quantity), quantity: quantity }
        end
    end
  end
end
