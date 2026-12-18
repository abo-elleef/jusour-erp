# frozen_string_literal: true

module Admin
  module Inventory
    class StockTransferTemplatesController < BaseController
      TEMPLATE_LINE_SORTS = %w[position ingredient order_limit].freeze
      STATUSES = %w[active inactive all].freeze
      # One page per template: a shell plus a Turbo frame that lazy-loads the
      # active tab from the same URL (?tab=), like the manufacturing template page.
      TAB_FRAME = "stock_transfer_template_tab"
      TABS = %w[overview items transfers].freeze
      TAB_PAGE_SIZE = 25
      INDEX_SORTS = {
        "name" => "lower(stock_transfer_templates.name)",
        "lines" => "lines_count",
        "last_used" => "last_used_on"
      }.freeze

      before_action :set_template, only: %i[show edit update destroy duplicate]

      def index
        authorize_inventory_index!(StockTransferTemplate)
        @status = params[:status].presence_in(STATUSES) || "active"
        @query = params[:q].to_s.strip
        @sort = params[:sort].presence_in(INDEX_SORTS.keys)
        @direction = params[:dir].to_s == "desc" ? "desc" : "asc"

        scope = StockTransferTemplate.search(@query)
        @status_counts = { "active" => scope.active.count, "all" => scope.count }
        @status_counts["inactive"] = @status_counts["all"] - @status_counts["active"]
        scope = scope.where(active: @status == "active") unless @status == "all"
        scope = scope.with_usage.includes(:default_from_location, :default_to_location)
        scope = scope.order(Arel.sql("#{INDEX_SORTS.fetch(@sort)} #{@direction} NULLS LAST")) if @sort
        @pagy, @templates = pagy(:offset, scope.ordered, limit: 50, count: @status_counts.fetch(@status))
      end

      def show
        authorize_inventory!(:show)
        @tab = params[:tab].presence_in(TABS) || TABS.first
        @tab_counts = {
          "items" => @template.stock_transfer_template_lines.count,
          "transfers" => @template.used_transfers.count
        }
        return unless turbo_frame_request_id == TAB_FRAME

        send(:"load_#{@tab}_tab")
        # The admin layout is set explicitly and would override turbo-rails'
        # bare frame layout.
        render "tab", layout: "turbo_rails/frame"
      end

      def new
        @template = StockTransferTemplate.new(active: true)
        authorize_inventory!(:transfer)
        load_form_data
        build_line_items
      end

      def create
        @template = StockTransferTemplate.new(template_params)
        authorize_inventory!(:transfer)
        if @template.save
          redirect_to admin_inventory_stock_transfer_template_path(@template),
            notice: t("flash.stock_transfer_template.created")
        else
          load_form_data
          build_line_items
          render :new, status: :unprocessable_entity
        end
      end

      def edit
        authorize_inventory!(:transfer)
        load_form_data
        build_line_items
      end

      def update
        authorize_inventory!(:transfer)
        if @template.update(template_params)
          redirect_to admin_inventory_stock_transfer_template_path(@template),
            notice: t("flash.stock_transfer_template.updated")
        else
          load_form_data
          build_line_items
          render :edit, status: :unprocessable_entity
        end
      end

      def destroy
        authorize_inventory!(:transfer)
        @template.destroy!
        redirect_to admin_inventory_stock_transfer_templates_path(params.permit(:status, :q, :sort, :dir)),
          notice: t("flash.stock_transfer_template.removed")
      end

      def duplicate
        authorize_inventory!(:transfer)
        copy = @template.duplicate
        if copy.save
          redirect_to edit_admin_inventory_stock_transfer_template_path(copy),
            notice: t("flash.stock_transfer_template.duplicated")
        else
          redirect_to admin_inventory_stock_transfer_template_path(@template),
            alert: duplicate_error(copy)
        end
      end

      private

      def set_template
        @template = StockTransferTemplate.find(params[:id])
      end

      def load_overview_tab
        @lines = template_lines
        @last_used_on = @template.used_transfers.maximum(:transferred_on)
        repeated_ids = helpers.duplicate_ingredient_ids(@lines)
        @attention = @lines.group_by(&:ingredient).filter_map do |ingredient, lines|
          reasons = []
          reasons << :inactive_item unless ingredient.active?
          reasons << :unit_unavailable if lines.any?(&:unit_unavailable?)
          reasons << :repeated if repeated_ids.include?(ingredient.id)
          [ingredient, reasons] if reasons.any?
        end
      end

      def load_items_tab
        @grouped_view = params[:grouped] == "1"
        @sort = TEMPLATE_LINE_SORTS.include?(params[:sort].to_s) ? params[:sort].to_s : "position"
        @direction = params[:dir].to_s == "desc" ? "desc" : "asc"
        lines = template_lines
        @duplicate_ingredient_ids = helpers.duplicate_ingredient_ids(lines)
        @lines = sort_template_lines(lines)
        load_line_stock
      end

      # Every transfer made from this template, newest first.
      def load_transfers_tab
        scope = @template.used_transfers.recent.includes(:from_location, :to_location, :requested_by)
        @pagy, @transfers = pagy(:offset, scope, limit: TAB_PAGE_SIZE)
      end

      def template_lines
        @template.stock_transfer_template_lines
          .includes(:unit_ref, ingredient: [:ingredient_category, :supply_location, :unit_ref, { ingredient_units: :unit_ref }])
          .to_a
      end

      # What each line's item has on hand where it leaves from (its dedicated
      # kitchen when it has one) and where it goes.
      def load_line_stock
        from = @template.default_from_location
        to = @template.default_to_location
        @line_sources = @lines.to_h do |line|
          [line.id, line.ingredient.dedicated_source_for(from: from, to: to) || from]
        end
        location_ids = [*@line_sources.values, to].compact.map(&:id).uniq
        @on_hand = IngredientLocation
          .where(ingredient_id: @lines.map(&:ingredient_id), location_id: location_ids)
          .pluck(:ingredient_id, :location_id, :quantity_on_hand)
          .to_h { |ingredient_id, location_id, quantity| [[ingredient_id, location_id], quantity] }
      end

      # Names the items to fix; "unit is invalid" alone doesn't say which of
      # eighty lines it means.
      def duplicate_error(copy)
        names = copy.stock_transfer_template_lines.select(&:unit_unavailable?).map { |line| line.ingredient.name }.uniq
        return copy.errors.full_messages.to_sentence if names.empty?

        t("inventory.stock_transfer_templates.duplicate_unit_error", items: names.to_sentence)
      end

      def template_params
        params.require(:stock_transfer_template).permit(
          :name, :active, :position, :notes,
          :default_from_location_id, :default_to_location_id,
          stock_transfer_template_lines_attributes: %i[
            id ingredient_id default_quantity unit position _destroy
          ]
        )
      end

      def load_form_data
        @locations = Location.active.ordered
        @ingredients = Ingredient.active.stocked.includes(:ingredient_category, :unit_ref, :count_unit_ref, ingredient_units: :unit_ref).order(:name)
        @ingredient_available_units = @ingredients.to_h do |i|
          [i.id, i.units_starting_with(i.default_count_unit).map { |u| [helpers.ingredient_unit_label(u), u] }]
        end
        ActiveRecord::Associations::Preloader.new(
          records: @template.stock_transfer_template_lines.select(&:ingredient_id),
          associations: { ingredient: :ingredient_category }
        ).call
      end

      def build_line_items
        return if @template.stock_transfer_template_lines.reject(&:marked_for_destruction?).any?

        @template.stock_transfer_template_lines.build
      end

      def record_for_policy
        @template || super
      end

      def sort_template_lines(lines)
        sorted = lines.sort_by { |line| helpers.template_line_sort_key(line, @sort) }
        sorted.reverse! if @direction == "desc"
        sorted
      end
    end
  end
end
