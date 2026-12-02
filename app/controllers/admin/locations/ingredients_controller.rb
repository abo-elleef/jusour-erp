# frozen_string_literal: true

module Admin
  module Locations
    class IngredientsController < Admin::BaseController
      before_action :set_location
      before_action :set_ingredient_location, only: %i[update destroy]

      SORT_COLUMNS = %w[code name branch_quantity status cost_per_unit_cents suppliers].freeze

      def index
        authorize @location, :show?, policy_class: LocationPolicy

        @stock_filter = %w[low out expiring].include?(params[:stock]) ? params[:stock] : nil
        @search       = params[:search].to_s.strip
        @sort         = SORT_COLUMNS.include?(params[:sort].to_s) ? params[:sort].to_s : "name"
        @direction    = params[:dir].to_s == "desc" ? "desc" : "asc"

        # All active ingredients, so every ingredient appears even if the branch
        # has never tracked it; the stock chips count within the same list.
        filtered = Ingredient.active
        filtered = filtered.where("ingredients.name ILIKE :q OR ingredients.code ILIKE :q", q: "%#{@search}%") if @search.present?

        loc_id = @location.id
        @ingredients = apply_branch_sort(apply_branch_stock_filter(
          filtered
            .includes(:ingredient_category, :suppliers, :unit_ref, :ingredient_units)
            .select("ingredients.*, COALESCE((SELECT quantity_on_hand FROM ingredient_locations WHERE ingredient_id = ingredients.id AND location_id = '#{loc_id}' LIMIT 1), 0) AS branch_quantity")
        ))

        il_map = @location.ingredient_locations.index_by(&:ingredient_id)
        @ingredient_location_map = il_map

        # Each chip counts the rows it would list if clicked.
        @stock_counts = {
          all: filtered.count,
          low: branch_low(filtered).count,
          out: branch_out(filtered).count,
          expiring: branch_expiring(filtered).count
        }

        @has_positive_stock = il_map.values.any? { |il| il.quantity_on_hand > 0 }

        @adjustment_types = StockAdjustment::ADJUSTMENT_TYPES
      end

      def update
        authorize @location, :update?, policy_class: LocationPolicy
        if @ingredient_location.update(ingredient_location_params)
          redirect_to admin_location_ingredients_path(@location),
            notice: t("flash.ingredient_location.updated")
        else
          redirect_to admin_location_ingredients_path(@location),
            alert: @ingredient_location.errors.full_messages.to_sentence
        end
      end

      def destroy
        authorize @location, :update?, policy_class: LocationPolicy
        @ingredient_location.destroy
        redirect_to admin_location_ingredients_path(@location),
          notice: t("flash.ingredient_location.removed")
      end

      def adjust
        authorize @location, :update?, policy_class: LocationPolicy
        ingredient = Ingredient.find(params[:id])
        ensure_ingredient_assigned!(ingredient)
        delta = ingredient.to_base(BigDecimal(params[:quantity_delta].to_s), params[:unit])

        StockAdjustment.create!(
          ingredient: ingredient,
          user: current_user,
          location: @location,
          quantity_delta: delta,
          unit: params[:unit].presence,
          adjustment_type: params[:adjustment_type],
          reason_notes: params[:reason_notes],
          maintain_batches: true
        )

        redirect_to admin_location_ingredients_path(@location),
          notice: t("flash.ingredient.adjusted")
      rescue ActiveRecord::RecordInvalid => e
        redirect_to admin_location_ingredients_path(@location),
          alert: e.record.errors.full_messages.to_sentence
      end

      def clear_stock
        authorize @location, :update?, policy_class: LocationPolicy

        if @location.central_kitchen?
          return render plain: t("inventory.clear_location_stock.errors.central_kitchen_not_allowed"),
                        status: :unprocessable_entity
        end

        result = ::Inventory::ClearLocationStockService.new(
          location: @location,
          user: current_user
        ).call

        redirect_to admin_location_ingredients_path(@location),
          notice: t("flash.ingredient_location.cleared", count: result.adjusted_count)
      rescue ::Inventory::ClearLocationStockService::Error => e
        redirect_to admin_location_ingredients_path(@location), alert: e.message
      end

      private

      def set_location
        @location = Location.find(params[:location_id])
      end

      def set_ingredient_location
        @ingredient_location = @location.ingredient_locations.find_by!(ingredient_id: params[:id])
      end

      def apply_branch_sort(scope)
        dir = @direction == "desc" ? "DESC" : "ASC"
        bq  = "(SELECT COALESCE(quantity_on_hand, 0) FROM ingredient_locations WHERE ingredient_id = ingredients.id AND location_id = '#{@location.id}' LIMIT 1)"
        name_tiebreak = "LOWER(ingredients.name) ASC"
        case @sort
        when "code"
          scope.order(Arel.sql("LOWER(ingredients.code) #{dir}, #{name_tiebreak}"))
        when "branch_quantity"
          scope.order(Arel.sql("#{bq} #{dir}, #{name_tiebreak}"))
        when "cost_per_unit_cents"
          scope.order(Arel.sql("ingredients.cost_per_unit_cents #{dir}, #{name_tiebreak}"))
        when "status"
          scope.order(Arel.sql(<<~SQL.squish))
            CASE
              WHEN #{bq} <= 0 THEN 0
              WHEN #{bq} <= COALESCE(ingredients.reorder_threshold, 0) THEN 1
              ELSE 2
            END #{dir}, #{name_tiebreak}
          SQL
        when "suppliers"
          scope.order(Arel.sql(<<~SQL.squish))
            (SELECT COUNT(*) FROM supplier_ingredients
             WHERE supplier_ingredients.ingredient_id = ingredients.id) #{dir},
            #{name_tiebreak}
          SQL
        else
          scope.order(Arel.sql("#{name_tiebreak}"))
        end
      end

      def apply_branch_stock_filter(scope)
        case @stock_filter
        when "low" then branch_low(scope)
        when "out" then branch_out(scope)
        when "expiring" then branch_expiring(scope)
        else scope
        end
      end

      # The rows whose badge reads "Low" here: stock above zero but at or under
      # this branch's reorder threshold (IngredientLocation#stock_status).
      def branch_low(scope)
        scope.where(
          "ingredients.id IN (SELECT ingredient_id FROM ingredient_locations WHERE location_id = ? AND quantity_on_hand > 0 AND reorder_threshold IS NOT NULL AND quantity_on_hand <= reorder_threshold)",
          @location.id
        )
      end

      # The rows whose badge reads "Out" here: nothing on hand, including an
      # ingredient this branch has never held stock of (no row at all).
      def branch_out(scope)
        scope.where(
          "ingredients.id NOT IN (SELECT ingredient_id FROM ingredient_locations WHERE location_id = ? AND quantity_on_hand > 0)",
          @location.id
        )
      end

      # Ingredients with a batch at this branch that expires soon.
      def branch_expiring(scope)
        scope.where(id: StockBatch.expiring_soon.where(location_id: @location.id).select(:ingredient_id))
      end

      def ingredient_location_params
        params.require(:ingredient_location).permit(:reorder_threshold, :max_quantity)
      end

      def ensure_ingredient_assigned!(ingredient)
        @location.ingredient_locations.find_or_create_by!(ingredient: ingredient) do |il|
          il.reorder_threshold = ingredient.reorder_threshold
          il.max_quantity      = ingredient.max_quantity
          il.quantity_on_hand  = 0
        end
      end
    end
  end
end
