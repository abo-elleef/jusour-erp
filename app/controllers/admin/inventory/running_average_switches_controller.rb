# frozen_string_literal: true

module Admin
  module Inventory
    # Step 6 of moving ingredient cost to a running weighted average: the
    # preview (typed cost vs average, and the last 30 days of food cost
    # repriced) and the switch itself (::Inventory::RunningAverageSwitch).
    # The ingredient list is filtered by chips (all / far off / in recipes)
    # and sorted by how far the average is from the typed cost; it lists only
    # ingredients whose cost would change, so no pagination.
    class RunningAverageSwitchesController < BaseController
      before_action :authorize_inventory_costs!
      FILTERS = %w[far recipes].freeze

      def show
        authorize_inventory_index!
        @switched_on = Current.company.ingredient_cost_from_average?
        @switched_at = CompanySetting.current&.ingredient_cost_from_average_at
        @preview = ::Inventory::RunningAverageSwitch.preview
        @filter = params[:filter] if FILTERS.include?(params[:filter])
        @rows = case @filter
                when "far" then @preview.ingredients.select(&:far?)
                when "recipes" then @preview.ingredients.select(&:in_recipes)
                else @preview.ingredients
                end
      end

      def create
        authorize_inventory!(:edit_costs)
        ::Inventory::RunningAverageSwitch.switch_on!
        redirect_to admin_inventory_running_average_switch_path, notice: t("inventory.running_average_switch.switched_on")
      end

      def destroy
        authorize_inventory!(:edit_costs)
        ::Inventory::RunningAverageSwitch.switch_off!
        redirect_to admin_inventory_running_average_switch_path, notice: t("inventory.running_average_switch.switched_off")
      end
    end
  end
end
