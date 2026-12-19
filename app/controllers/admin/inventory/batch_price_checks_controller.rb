# frozen_string_literal: true

module Admin
  module Inventory
    # Step 1 of moving ingredient cost to a running weighted average: the stock
    # batches whose price is wrong, before they become the starting average
    # (see ::Inventory::BatchPriceCheck). One card per ingredient, biggest
    # effect on stock value first. No pagination: it lists only ingredients
    # with a problem, a few dozen at most, and shrinks as they are fixed.
    # Filtered by branch and problem kind. Above them, the ingredients whose own
    # cost is wrong after a unit rate correction (::Inventory::RateChangeCost).
    class BatchPriceChecksController < BaseController
      before_action :authorize_inventory_costs!
      def index
        authorize_inventory_index!
        @locations = Location.ordered
        @location = @locations.find_by(id: params[:location_id]) if params[:location_id].present?
        kind = params[:kind] if ::Inventory::BatchPriceCheck::KINDS.include?(params[:kind])
        @check = ::Inventory::BatchPriceCheck.new(location_id: @location&.id, kind: kind)
        @kind = @check.kind
        @fixed_ingredient = Ingredient.find_by(id: params[:fixed_ingredient_id]) if params[:fixed].present?
        @costs_to_correct = ::Inventory::RateChangeCost.pending
        @corrected_ingredient = Ingredient.find_by(id: params[:corrected_ingredient_id]) if params[:corrected_ingredient_id].present?
      end

      # Gives one ingredient's fixable batches (or the ones picked) the price of
      # its last invoice. Invoice mismatches are fixed on the invoice instead.
      def fix
        authorize_inventory!(:edit_costs)
        ingredient = Ingredient.find(params[:ingredient_id])
        batch_ids = Array(params[:batch_ids]).presence
        fixed = ::Inventory::BatchPriceCheck.fix!(ingredient: ingredient, batch_ids: batch_ids)

        # Back into the list's Turbo Frame, so the page keeps its scroll; the
        # result shows inside the frame (a flash outside it would not render).
        redirect_to admin_inventory_batch_price_checks_path(
          params.permit(:location_id, :kind).to_h.merge(fixed: fixed.size, fixed_ingredient_id: ingredient.id)
        )
      end
    end
  end
end
