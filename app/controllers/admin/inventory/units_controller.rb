# frozen_string_literal: true

module Admin
  module Inventory
    class UnitsController < BaseController
      before_action :set_unit, only: %i[show edit update destroy]

      SORT_COLUMNS = %w[name].freeze
      # A shell plus a Turbo frame that lazy-loads the active tab from the same
      # URL (?tab=), like the transfer template page.
      TAB_FRAME = "unit_tab"
      TAB_PAGE_SIZE = 50

      def index
        authorize_inventory_index!(Unit)
        load_units
        @unit = Unit.new
      end

      def show
        authorize_inventory!(:show)
        @usage = ::Inventory::UnitUsage.new(@unit)
        load_tabs
        return unless turbo_frame_request_id == TAB_FRAME

        if @tab == "documents"
          @documents = @usage.documents(visible_document_kinds)
        else
          @pagy, @rows = pagy(:offset, @usage.public_send(@tab), limit: TAB_PAGE_SIZE, count: @tab_counts[@tab])
        end
        if @tab == "combinations"
          @modifiers = ::Modifier.where(id: @rows.flat_map { |line| line.combination_recipe.modifier_ids }).index_by(&:id)
        end
        # The admin layout is set explicitly and would override turbo-rails'
        # bare frame layout.
        render "tab", layout: "turbo_rails/frame"
      end

      def new
        authorize_inventory!(:manage_settings)
        @unit = Unit.new
      end

      def create
        authorize_inventory!(:manage_settings)
        @unit = Unit.new(unit_params)
        if @unit.save
          redirect_to admin_inventory_units_path, notice: t("flash.unit.created")
        else
          load_units
          render :index, status: :unprocessable_entity
        end
      end

      def edit
        authorize_inventory!(:manage_settings)
      end

      def update
        authorize_inventory!(:manage_settings)
        if @unit.update(unit_params)
          redirect_to admin_inventory_units_path, notice: t("flash.unit.updated")
        else
          render :edit, status: :unprocessable_entity
        end
      end

      def destroy
        authorize_inventory!(:manage_settings)
        if @unit.in_use?
          redirect_to admin_inventory_units_path,
            alert: t("flash.unit.cannot_delete_in_use")
        else
          @unit.destroy
          redirect_to admin_inventory_units_path, notice: t("flash.unit.removed")
        end
      end

      private

      def set_unit
        @unit = Unit.find(params[:id])
      end

      # Ingredients and documents always show; the rest only when the unit is
      # used there, so a business without a menu sees no menu tabs.
      def load_tabs
        kinds = %w[recipes modifiers combinations]
        kinds << "templates" if can_see_manufacturing?
        @tab_counts = { "ingredients" => @usage.ingredients.count }
        kinds.each do |kind|
          count = @usage.public_send(kind).count
          @tab_counts[kind] = count if count.positive?
        end
        @tabs = @tab_counts.keys + ["documents"]
        @tab = params[:tab].presence_in(@tabs) || @tabs.first
      end

      # Only kinds whose own list the user can open.
      def visible_document_kinds
        kinds = %i[stock_transfers stock_transfer_templates stock_takes stock_adjustments]
        kinds += %i[vendor_invoices vendor_credit_notes] if inventory_policy.view_costs?
        if Current.company&.feature_enabled?(:ar_credit_sales) && current_user.can?("customers:manage")
          kinds += %i[customer_invoices credit_notes]
        end
        kinds
      end

      def can_see_manufacturing?
        Current.company&.feature_enabled?(:manufacturing) && current_user.can?("inventory:manufacturing")
      end

      def load_units
        @sort = SORT_COLUMNS.include?(params[:sort].to_s) ? params[:sort].to_s : nil
        @direction = params[:dir].to_s == "desc" ? "desc" : "asc"
        @units = if @sort == "name"
          Unit.order(Arel.sql("LOWER(units.name) #{@direction == "desc" ? "DESC" : "ASC"}"))
        else
          Unit.ordered
        end
      end

      def record_for_policy
        @unit || Ingredient.new
      end

      def unit_params
        # The `system` flag is seed provenance only and never user-settable.
        # Names are freely editable — references are by id, so a rename can't
        # orphan anything (built-in and custom units are treated identically).
        params.require(:unit).permit(:name, :active, :position)
      end
    end
  end
end
