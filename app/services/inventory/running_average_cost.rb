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
  # The average starts from the stock on hand (#seed): the value of the
  # batches still holding stock ÷ their quantity, after the batch price check
  # has cleaned their prices. From then on .record! moves it, called before
  # the batches change, from:
  #   - a vendor invoice line received (+) or reversed by an edit (−)
  #   - landed cost finalized (a value change on what is still in stock)
  #   - a manufacturing run's output (+) or its reversal (−)
  # Nothing else moves it. Transfers, stock counts, resyncs, credit-note
  # returns, customer returns and consumption move stock at the average.
  #
  # When stock runs out the average stays: a sold-out item is not free. The
  # next receipt then sets the price on its own (nothing on hand to weigh).
  # An ingredient with no average yet starts from its stock's own value, or,
  # with no stock, from its first receipt. Free units on an invoice (a
  # "10 + 1" offer) count at zero: they really do lower what each unit cost.
  # Once the company switches over (Admin::Inventory::RunningAverageSwitches,
  # CompanySetting#ingredient_cost_from_average), .record! also writes the
  # average into cost_per_unit_cents, the cost recipes, valuation and COGS
  # read. Written with update_columns like the average itself: the batches are
  # its history, and an audit row per receipt would bury the hand edits.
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
    def self.next_average(average:, on_hand:, quantity:, unit_cost:)
      after_change(average: average, on_hand: on_hand, quantity: quantity,
                   value_cents: quantity.to_d * unit_cost.to_d)
    end

    # The average after +quantity+ worth +value_cents+ is added to +on_hand+
    # (both negative for a reversal; quantity zero for a price correction).
    #
    # - On hand at or below zero counts as nothing on hand: what was there is
    #   gone (on hand may go negative — end-of-day manufacturing books usage
    #   before the receipt), so stock coming in sets the price on its own.
    #   With no average yet, likewise.
    # - When nothing would be left, or the value would go below zero, the
    #   average stays: there is no stock left to carry a new figure.
    def self.after_change(average:, on_hand:, quantity:, value_cents:)
      quantity = quantity.to_d
      value = value_cents.to_d
      on_hand = [on_hand.to_d, 0].max
      average = average&.to_d

      if quantity.positive? && (average.nil? || on_hand.zero?)
        # Free units with nothing else on hand say nothing about what the
        # ingredient costs: keep the average rather than drop it to zero.
        return UnitCost.round(average) if average && !value.positive?

        return UnitCost.round(value / quantity)
      end
      return UnitCost.round(average) if average.nil?

      left = on_hand + quantity
      return UnitCost.round(average) unless left.positive?

      result = (on_hand * average + value) / left
      UnitCost.round(result.negative? ? average : result)
    end

    # Moves +ingredient+'s average for stock coming in, a receipt reversed, or
    # a receipt's price corrected. Call it BEFORE the batches change: on hand
    # is read from them. Locks the ingredient row so two receipts at once
    # cannot both start from the same average.
    def self.record!(ingredient:, quantity:, value_cents:)
      return if quantity.to_d.zero? && value_cents.to_d.zero?

      Ingredient.transaction do
        locked = Ingredient.lock.find(ingredient.id)
        on_hand, shelf_value = StockBatch.with_stock.where(ingredient_id: locked.id)
          .pick(Arel.sql("SUM(quantity_remaining)"), Arel.sql("SUM(quantity_remaining * cost_per_unit_cents)"))
        on_hand = on_hand.to_d
        current = locked.average_cost_cents && UnitCost.round(locked.average_cost_cents)
        # No average yet but stock on the shelf (it came in by a count or a
        # transfer, say): that stock starts the average at its own value, so a
        # first receipt does not price it as if it were not there.
        starting = current || (on_hand.positive? ? UnitCost.round(shelf_value.to_d / on_hand) : nil)

        average = after_change(average: starting, on_hand: on_hand,
                               quantity: quantity, value_cents: value_cents)

        changes = {}
        changes.update(average_cost_cents: average, average_cost_at: Time.current) if average != current
        if average&.positive? && locked.company.ingredient_cost_from_average? &&
           average != UnitCost.round(locked.cost_per_unit_cents)
          changes[:cost_per_unit_cents] = average
        end
        locked.update_columns(changes) if changes.any?
      end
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
