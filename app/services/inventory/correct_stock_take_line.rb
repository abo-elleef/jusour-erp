# frozen_string_literal: true

module Inventory
  # Puts a wrong count on an already-applied stock take line right, in place,
  # so the take and every report read from it show what should have been typed
  # (e.g. 2500 typed in grams but saved in a 10 kg unit = 25,000 kg).
  #
  # It undoes what CompleteStockTakeJob did for that one line — removes its
  # cycle_count_correction row, the overage batch that row created, and its
  # effect on the location balance — then saves the right count and applies
  # the new difference the same way the job does, dated like the original.
  #
  # Refuses, changing nothing, when the line cannot be undone exactly:
  # - the ingredient moved at this location after the correction (the balance
  #   and batch draw-downs since then were built on the wrong number);
  # - its overage batch (wrong correction was an addition) has been drawn from.
  #
  # A wrong removal is undone by putting its quantity back as one batch at the
  # cost the removal was booked at: which batches it drew down is not
  # recorded, but the stock value comes back the same.
  #
  # Batches go through Inventory::BatchLedger like every other movement, so a
  # put-back first pays back a negative balance.
  class CorrectStockTakeLine
    Error = Class.new(StandardError)

    attr_reader :item, :counted_quantity, :counted_unit

    def initialize(item:, counted_quantity:, counted_unit:)
      @item = item
      @counted_quantity = counted_quantity.to_d
      @counted_unit = counted_unit
    end

    # What would change, without writing anything.
    def plan
      check!
      old = old_adjustment
      new_variance = new_base_quantity - item.expected_quantity.to_d
      {
        ingredient: ingredient.name,
        location: take.location.name,
        was: "#{fmt(item.counted_quantity)} #{item.counted_unit} = #{fmt(item.base_counted_quantity)} #{ingredient.unit}",
        becomes: "#{fmt(counted_quantity)} #{counted_unit} = #{fmt(new_base_quantity)} #{ingredient.unit}",
        expected: fmt(item.expected_quantity),
        old_variance: fmt(item.variance),
        new_variance: fmt(new_variance),
        old_adjustment: old&.id,
        removes_batch: old && overage_batch(old)&.id,
        on_hand_now: fmt(location_stock.quantity_on_hand),
        on_hand_after: fmt(location_stock.quantity_on_hand.to_d - old&.quantity_delta.to_d + new_variance)
      }
    end

    def call
      ActiveRecord::Base.transaction do
        location_stock.lock!
        check!
        old = old_adjustment
        created_at = old&.created_at || take.completed_at || Time.current
        user = old&.user || take.user

        undo!(old) if old

        item.counted_quantity = counted_quantity
        item.counted_unit = counted_unit
        item.calculate_variance!
        item.adjusted = false
        item.save!

        apply!(user, created_at) unless item.variance.to_d.zero?
        item.update!(adjusted: true)
      end
      item
    end

    private

    def take = item.stock_take
    def ingredient = item.ingredient

    def location_stock
      @location_stock ||= IngredientLocation.find_by!(ingredient: ingredient, location: take.location)
    end

    def new_base_quantity
      ingredient.to_base(counted_quantity, counted_unit)
    end

    def old_adjustment
      rows = StockAdjustment.where(source: take, ingredient: ingredient, location: take.location,
                                   adjustment_type: "cycle_count_correction").to_a
      raise Error, "#{ingredient.name}: more than one correction row for this line" if rows.size > 1

      rows.first
    end

    def overage_batch(adjustment)
      StockBatch.find_by(ingredient: ingredient, location: take.location, batch_reference: "ADJ-#{adjustment.id}")
    end

    def check!
      raise Error, "take is #{take.status}, not completed" unless take.status == "completed"
      raise Error, "counted quantity must not be negative" if counted_quantity.negative?
      unless ingredient.available_units.include?(counted_unit)
        raise Error, "#{ingredient.name}: unknown unit #{counted_unit.inspect}"
      end

      old = old_adjustment
      return if old.nil?

      later = StockAdjustment.where(ingredient: ingredient, location: take.location)
        .where.not(id: old.id)
        .where("created_at >= ?", old.created_at)
      raise Error, "#{ingredient.name}: #{later.count} movement(s) since the take — cannot undo exactly" if later.exists?
      return unless old.quantity_delta.to_d.positive?

      batch = overage_batch(old)
      raise Error, "#{ingredient.name}: overage batch ADJ-#{old.id} not found" if batch.nil?
      # The part that paid back a negative balance was never in the batch.
      untouched = batch.quantity_received.to_d - batch.deficit_covered.to_d
      if batch.quantity_remaining.to_d != untouched || batch.stock_adjustments.exists?
        raise Error, "#{ingredient.name}: overage batch ADJ-#{old.id} has been drawn from"
      end
    end

    def undo!(old)
      if old.quantity_delta.to_d.positive?
        overage_batch(old).destroy!
      else
        Inventory::BatchLedger.add(
          ingredient: ingredient,
          location: take.location,
          quantity: -old.quantity_delta.to_d,
          balance_before: location_stock.quantity_on_hand,
          cost_per_unit_cents: Inventory::UnitCost.of(old.unit_cost_cents),
          received_on: old.created_at.to_date,
          batch_reference: "ADJ-#{old.id}-undo"
        )
      end
      location_stock.update!(quantity_on_hand: location_stock.quantity_on_hand.to_d - old.quantity_delta.to_d)
      old.destroy!
    end

    # Same attributes CompleteStockTakeJob#apply_variances! writes.
    def apply!(user, created_at)
      attrs = {
        ingredient: ingredient,
        user: user,
        location: take.location,
        quantity_delta: item.variance,
        adjustment_type: "cycle_count_correction",
        reason_notes: ["Stock take ##{take.id}", item.reason_label, item.note].compact.join(" · ").truncate(255),
        source: take,
        maintain_batches: true
      }
      if item.variance.to_d.positive?
        attrs[:batch_cost_per_unit_cents] = Inventory::LocationUnitCost.call(ingredient: ingredient, location: take.location)
      end
      adjustment = StockAdjustment.create!(attrs)
      adjustment.update_columns(created_at: created_at, updated_at: created_at)
    end

    def fmt(value)
      value.nil? ? "—" : value.to_d.round(3).to_s("F")
    end
  end
end
