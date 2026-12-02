# frozen_string_literal: true

module Inventory
  # One-off clean-up for the batches built up before Inventory::BatchLedger:
  # brings one ingredient's batches at one location back to max(0, balance),
  # the rule the ledger keeps from now on. Balances, stock movements and their
  # costs are left alone; only batch quantities change.
  #
  # - Negative batches (old vendor-invoice edit reversals) go to zero.
  # - Extra quantity comes off oldest-first, the same order consumption would
  #   have drawn it, so stale and expired remnants go before recent stock.
  # - A shortfall (balance above what the batches hold) gets one batch at the
  #   location's current unit cost, so the stock is FIFO-costed again.
  # - Batches with no location (from before branches) belong to no balance and
  #   go to zero; pass location: nil for those.
  #
  # #plan reports what would change and writes nothing; #call applies it.
  class ResyncLocationBatches
    TOLERANCE = BigDecimal("0.0005")

    Change = Struct.new(:batch_id, :batch_reference, :received_on, :expires_on, :from, :to, keyword_init: true)
    Result = Struct.new(:ingredient, :location, :balance, :target, :batches_before, :changes, :added, keyword_init: true) do
      def changed? = changes.any? || added.present?
      def trimmed = changes.sum(0.to_d) { |c| [c.from - c.to, 0].max }
    end

    def initialize(ingredient:, location:)
      @ingredient = ingredient
      @location = location
    end

    def plan
      build_result
    end

    def call
      ActiveRecord::Base.transaction do
        result = build_result(lock: true)
        result.changes.each do |change|
          StockBatch.find(change.batch_id).update!(quantity_remaining: change.to)
        end
        if result.added
          @ingredient.stock_batches.create!(
            location: @location,
            quantity_received: result.added,
            quantity_remaining: result.added,
            cost_per_unit_cents: Inventory::LocationUnitCost.call(ingredient: @ingredient, location: @location),
            received_on: Date.current,
            batch_reference: "RESYNC-#{Date.current.strftime('%Y%m%d')}"
          )
        end
        result
      end
    end

    private

    # The dry run takes no row locks, so it can run in a read-only transaction.
    def build_result(lock: false)
      scope = @ingredient.stock_batches.where(location: @location).fifo_order
      batches = (lock ? scope.lock : scope).to_a
      balance = @location ? Inventory::BatchLedger.balance_at(@ingredient, @location) : 0.to_d
      target = [balance, 0.to_d].max
      changes = []

      batches.each do |batch|
        next unless batch.quantity_remaining.to_d.negative?

        changes << change_for(batch, 0.to_d)
      end

      positive = batches.select { |b| b.quantity_remaining.to_d.positive? }
      excess = positive.sum(0.to_d) { |b| b.quantity_remaining.to_d } - target
      added = nil

      if excess > TOLERANCE
        positive.each do |batch|
          break if excess <= 0

          take = [batch.quantity_remaining.to_d, excess].min
          changes << change_for(batch, batch.quantity_remaining.to_d - take)
          excess -= take
        end
      elsif excess < -TOLERANCE && @location
        added = -excess
      end

      Result.new(
        ingredient: @ingredient, location: @location, balance: balance, target: target,
        batches_before: batches.sum(0.to_d) { |b| b.quantity_remaining.to_d }, changes: changes, added: added
      )
    end

    def change_for(batch, to)
      Change.new(batch_id: batch.id, batch_reference: batch.batch_reference, received_on: batch.received_on,
                 expires_on: batch.expires_on, from: batch.quantity_remaining.to_d, to: to)
    end
  end
end
