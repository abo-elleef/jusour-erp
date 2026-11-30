# frozen_string_literal: true

module Inventory
  # How much of one ingredient should be on the shelf at the end of a period,
  # and how that compares with what the system holds:
  #
  #   opening + received - used by sales (from recipes) - other out = expected
  #   book (opening + every movement in the period) - expected       = difference
  #
  # "Used by sales" is the theoretical figure the caller already worked out
  # (IngredientUsageService), not the consumption rows: a sale whose recipe was
  # missing or wrong when it was rung up then shows here as a difference,
  # instead of hiding inside a system balance that never moved.
  #
  # Count corrections and day-close clears are neither received nor used: they
  # are the system catching up with what was found, so they get their own line
  # and stay inside the book balance only. After a real count the difference is
  # therefore real loss (waste, theft, recipe set too low).
  #
  # One branch, or all branches together (location nil). All branches is the
  # branches only, not the central kitchen, so stock the kitchen sends a branch
  # counts as received, while a transfer from one branch to another is stock
  # moving between shelves and is left out of both sides.
  #
  # Movements are read by business day (StockAdjustment.on_business_days): a
  # sale's draw-down on its order's business day, as the theoretical figure is,
  # so an order completed after midnight or at a late shift close does not show
  # as a difference on one day and the opposite one on the next. A stock
  # take's correction is on the take's business day; every other movement is
  # on the calendar day it was written.
  class StockReconciliationService
    RECEIVED_GROUPS = {
      purchases: %w[delivery vendor_invoice],
      transfers_in: %w[transfer_in consolidation_in],
      production: %w[production_output],
      manual_add: %w[manual_add customer_return]
    }.freeze

    OTHER_OUT_GROUPS = {
      waste: %w[waste_spoilage waste_prep waste_overproduction],
      transfers_out: %w[transfer_out consolidation_out],
      production: %w[production_consumption],
      manual_remove: %w[manual_remove vendor_credit_note]
    }.freeze

    # What sales actually took out of stock. Replaced by the theoretical figure
    # in the expected balance; still part of the book balance.
    SALES_TYPES = %w[consumption customer_sale].freeze

    COUNT_TYPES = %w[cycle_count_correction clear_all_stock].freeze

    Result = Struct.new(:opening, :received, :received_by_group, :sales_used, :other_out,
                        :other_out_by_group, :counts, :expected, :book, :difference, keyword_init: true)

    def initialize(ingredient, start_date, end_date, theoretical_quantity:, location: nil)
      @ingredient = ingredient
      @start_date = start_date.to_date
      @end_date = end_date.to_date
      @theoretical = theoretical_quantity.to_d
      @location = location
    end

    def call
      opening = movements.before_business_day(@start_date).sum(:quantity_delta).to_d
      by_type = movements.on_business_days(@start_date, @end_date)
        .group(:adjustment_type).sum(:quantity_delta).transform_values(&:to_d)

      received_by_group = RECEIVED_GROUPS.transform_values { |types| sum_types(by_type, types) }
      other_out_by_group = OTHER_OUT_GROUPS.transform_values { |types| -sum_types(by_type, types) }
      received = received_by_group.values.sum
      other_out = other_out_by_group.values.sum
      expected = opening + received - @theoretical - other_out
      book = opening + by_type.values.sum

      Result.new(
        opening: opening, received: received, received_by_group: received_by_group,
        sales_used: @theoretical, other_out: other_out, other_out_by_group: other_out_by_group,
        counts: sum_types(by_type, COUNT_TYPES), expected: expected, book: book, difference: book - expected
      )
    end

    private

    def sum_types(by_type, types)
      types.sum { |type| by_type.fetch(type, 0.to_d) }
    end

    def movements
      scope = StockAdjustment.where(ingredient_id: @ingredient.id)
      return scope.where(location_id: @location.id) if @location

      branch_ids = Location.branches.pluck(:id)
      scope.where(location_id: branch_ids).where(<<~SQL.squish, branch_ids: branch_ids)
        stock_adjustments.stock_transfer_id IS NULL OR NOT EXISTS (
          SELECT 1 FROM stock_transfers st
          WHERE st.id = stock_adjustments.stock_transfer_id
            AND st.from_location_id IN (:branch_ids) AND st.to_location_id IN (:branch_ids)
        )
      SQL
    end
  end
end
