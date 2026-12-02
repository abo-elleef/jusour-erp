# frozen_string_literal: true

module Inventory
  # The one place stock batches are added to and drawn from, so a location's
  # batches always hold exactly max(0, its balance).
  #
  # A balance may go negative (sales before the day's manufacturing is booked,
  # for example). A draw then takes what the batches hold and the rest is the
  # deficit, carried by the negative balance alone. The next addition pays that
  # deficit back before it leaves anything in its batch: quantity_received is the
  # full amount, quantity_remaining only what is left, deficit_covered the
  # difference. Before this, every addition kept its full quantity, so each
  # deficit came back as stock that did not exist, sat at the front of FIFO, and
  # left the real dated batches behind it to expire untouched.
  module BatchLedger
    Draw = Struct.new(:taken, :cost_cents, keyword_init: true)

    module_function

    # Takes up to +quantity+ from +batches+ oldest-first and returns how much
    # it took and what that cost. Whatever the batches cannot cover is the
    # caller's balance going negative; nothing is recorded for it here.
    def draw(batches, quantity)
      remaining = quantity.to_d
      taken = 0.to_d
      cost_cents = 0.to_d

      batches.fifo_order.with_stock.each do |batch|
        break if remaining <= 0

        take = [batch.quantity_remaining.to_d, remaining].min
        batch.update!(quantity_remaining: batch.quantity_remaining.to_d - take)
        taken += take
        cost_cents += take * batch.cost_per_unit_cents.to_d
        remaining -= take
      end

      Draw.new(taken: taken, cost_cents: cost_cents)
    end

    # The location's batches for an ingredient, the scope draws run against.
    def batches_at(ingredient, location)
      ingredient.stock_batches.where(location: location)
    end

    # Creates the batch for +quantity+ arriving at +location+. +balance_before+
    # is the location balance before this addition is booked; callers that
    # create the batch before their StockAdjustment can leave it out.
    def add(ingredient:, location:, quantity:, balance_before: nil, **attributes)
      quantity = quantity.to_d
      covered = deficit_covered(ingredient, location, quantity, balance_before)

      StockBatch.create!(
        ingredient: ingredient,
        location: location,
        quantity_received: quantity,
        quantity_remaining: quantity - covered,
        deficit_covered: covered,
        **attributes
      )
    end

    # How much of +quantity+ goes to paying back a negative balance.
    def deficit_covered(ingredient, location, quantity, balance_before = nil)
      return 0.to_d if location.nil? || quantity <= 0

      balance_before = balance_at(ingredient, location) if balance_before.nil?
      deficit = [-balance_before.to_d, 0].max
      [deficit, quantity].min
    end

    def balance_at(ingredient, location)
      IngredientLocation.where(ingredient: ingredient, location: location).pick(:quantity_on_hand).to_d
    end
  end
end
