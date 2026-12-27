# frozen_string_literal: true

module Admin
  module Inventory
    class ManufacturingTemplatesController < BaseController
      before_action { require_feature!(:manufacturing) }
      before_action :authorize_manufacturing_access!
      before_action :set_template, only: %i[show print edit update destroy duplicate]

      # One page per template: a shell plus a Turbo frame that lazy-loads the
      # active tab from the same URL (?tab=), like the menu item page. The
      # Details tab is the edit form, so there is no separate edit page.
      # Production is recorded on the production screen, not here.
      TAB_FRAME = "manufacturing_template_tab"
      TABS = %w[details locations runs history].freeze
      TAB_PAGE_SIZE = 25

      def index
        authorize_inventory_index!(ManufacturingTemplate)
        @templates = ManufacturingTemplate.includes(:output_ingredient, :manufacturing_template_lines).ordered
        @sortable = true
      end

      def reorder
        authorize_inventory!(:update)
        positions = params[:positions].presence || JSON.parse(request.body.read).fetch("positions")
        positions.each do |id, position|
          ManufacturingTemplate.where(id: id).update_all(position: position.to_i)
        end
        head :ok
      end

      def show
        authorize_inventory!(:show)
        @tabs = TABS
        @tab = TABS.include?(params[:tab]) ? params[:tab] : TABS.first
        return unless turbo_frame_request_id == TAB_FRAME

        send(:"load_#{@tab}_tab")
        # The admin layout is set explicitly and would override turbo-rails'
        # bare frame layout.
        render "tab", layout: "turbo_rails/frame"
      end

      # A paper sheet of the template's inputs and output, with blank columns
      # for what the kitchen actually used and produced, signed off by the
      # store manager. Printed from the browser (or saved as PDF there). No
      # costs: it goes to the kitchen floor.
      def print
        authorize_inventory!(:show)
        @templates = [@template]
        render :print, layout: "print_a4"
      end

      # Every active template's sheet, one per page.
      def print_all
        authorize_inventory_index!(ManufacturingTemplate)
        @templates = ManufacturingTemplate.active.ordered
          .includes(:output_ingredient, :main_ingredient, manufacturing_template_lines: :ingredient)
        render :print, layout: "print_a4"
      end

      def new
        @template = ManufacturingTemplate.new(active: false, yield_quantity: 1)
        authorize_inventory!(:create)
        load_form_data
        build_line_items
      end

      def create
        @template = ManufacturingTemplate.new(template_params)
        authorize_inventory!(:create)
        if @template.save
          redirect_to admin_inventory_manufacturing_template_path(@template),
            notice: t("flash.manufacturing_template.created")
        else
          load_form_data
          build_line_items
          render :new, status: :unprocessable_entity
        end
      end

      # Editing happens on the page's Details tab; old links land there.
      def edit
        authorize_inventory!(:update)
        redirect_to admin_inventory_manufacturing_template_path(@template)
      end

      def update
        authorize_inventory!(:update)
        # Two tabs save here: the recipe form and the locations.
        tab = params[:tab] == "locations" ? "locations" : "details"
        if @template.update(template_params)
          redirect_to admin_inventory_manufacturing_template_path(@template, tab: (tab unless tab == TABS.first)),
            notice: t("flash.manufacturing_template.updated")
        else
          # The whole page again, the saved tab drawn in place with the errors.
          @tabs = TABS
          @tab = tab
          @inline_tab = true
          send(:"load_#{tab}_tab")
          render :show, status: :unprocessable_entity
        end
      end

      def destroy
        authorize_inventory!(:destroy)
        if @template.manufacturing_runs.exists?
          redirect_to admin_inventory_manufacturing_templates_path,
            alert: t("flash.manufacturing_template.cannot_delete_with_runs")
        else
          @template.destroy!
          redirect_to admin_inventory_manufacturing_templates_path,
            notice: t("flash.manufacturing_template.removed")
        end
      end

      # The copy opens on its Details tab, ready to rename and adjust.
      def duplicate
        authorize_inventory!(:create)
        copy = @template.duplicate
        if copy.save
          redirect_to admin_inventory_manufacturing_template_path(copy),
            notice: t("flash.manufacturing_template.duplicated")
        else
          redirect_to admin_inventory_manufacturing_template_path(@template),
            alert: duplicate_error(copy)
        end
      end

      private

      # Names the inputs to fix; "unit is invalid" alone doesn't say which line.
      def duplicate_error(copy)
        names = copy.manufacturing_template_lines.select(&:unit_unavailable?).map { |line| line.ingredient.name }
        return copy.errors.full_messages.to_sentence if names.empty?

        t("inventory.manufacturing.templates.duplicate_unit_error", items: names.to_sentence)
      end

      def set_template
        @template = ManufacturingTemplate.find(params[:id])
        @manufacturing_template = @template
      end

      # The template's settings and input lines: the edit form for those who
      # may edit, read-only otherwise (the form is drawn disabled).
      def load_details_tab
        @can_edit = inventory_policy.update?
        load_form_data
        build_line_items if @can_edit
      end

      # How each location uses the template, read-only for those who may not edit.
      def load_locations_tab
        @can_edit = inventory_policy.update?
        @production_locations = Location.active.central_kitchens.ordered.to_a + Location.active.branches.ordered.to_a
      end

      # Every production run of this template, newest first.
      def load_runs_tab
        @pagy, @runs = pagy(:offset, @template.manufacturing_runs.includes(:user, :location).recent, limit: TAB_PAGE_SIZE)
      end

      # The template's own changes and its input lines'.
      def load_history_tab
        @audits = @template.own_and_associated_audits.includes(:user).reorder(created_at: :desc)
      end

      def template_params
        params.require(:manufacturing_template).permit(
          :name, :output_ingredient_id, :yield_quantity, :yield_unit, :active, :position, :notes,
          :control_mode, :main_ingredient_id,
          manufacturing_template_lines_attributes: %i[id ingredient_id quantity_used unit _destroy],
          manufacturing_template_locations_attributes: %i[id location_id mode]
        )
      end

      def load_form_data
        @ingredients = Ingredient.active.stocked.includes(:ingredient_units).order(:name)
        @ingredient_available_units = @ingredients.to_h do |i|
          [i.id, i.available_units.map { |u| [helpers.ingredient_unit_label(u), u] }]
        end
        # Standard cost per base unit and each unit's base factor, so the form
        # prices every input line (and its share of the total) as it is typed.
        # The template's own lines are priced too, even when their ingredient
        # is no longer active and so missing from the picker list.
        # Nothing is priced for someone who may not see costs.
        return @ingredient_costs = {} unless inventory_policy.view_costs?

        line_ingredients = @template.manufacturing_template_lines.filter_map(&:ingredient)
        @ingredient_costs = (@ingredients.to_a | line_ingredients).to_h do |i|
          [i.id, { cost: i.cost_per_unit_cents.to_f,
                   factors: i.available_units.to_h { |u| [u, i.base_units_per(u).to_f] } }]
        end
      end

      # Input lines are managed dynamically in the form (add/remove). Only seed a
      # single blank row when there are none, so the user always has one to fill.
      def build_line_items
        return if @template.manufacturing_template_lines.reject(&:marked_for_destruction?).any?

        @template.manufacturing_template_lines.build
      end
    end
  end
end
