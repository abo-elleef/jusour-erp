# frozen_string_literal: true

module Admin
  module Inventory
    # Units setup: every ingredient whose main unit is not its smallest one, with
    # a suggested new main unit and pack size, for the owner to check and then
    # convert in one go (Inventory::RebaseIngredientsJob). Nothing converts on
    # its own.
    class UnitsSetupController < BaseController
      NEEDS = %w[needed optional all].freeze

      def index
        authorize_inventory_index!(Unit)
        @need = NEEDS.include?(params[:need].to_s) ? params[:need].to_s : "needed"
        ingredients = Ingredient.includes(:ingredient_category, :unit_ref, :count_unit_ref, ingredient_units: :unit_ref)
          .order(:name)
        @proposals = ::Inventory::UnitsSetupProposal.call(ingredients: ingredients)
        @counts = { "needed" => @proposals.count(&:needed?), "optional" => @proposals.count { |p| !p.needed? } }
        @proposals = @proposals.select { |p| @need == "all" || (p.needed? ? "needed" : "optional") == @need }
        @units = Unit.active.ordered
        @open_drawer_sessions = CashDrawerSession.open.includes(:user, :location).order(:created_at).to_a
        @open_drawers = @open_drawer_sessions.size
        # With a drawer open, only ingredients a sale can deduct are held back.
        @blocked_ids = @open_drawers.positive? ? ::Inventory::RebaseIngredient.sold_ingredient_ids(@proposals.map(&:id)) : Set.new
        @runs = UnitRebaseRun.recent_first.includes(:user).limit(5)
      end

      def create
        authorize_inventory!(:manage_settings)

        items = approved_items
        if items.empty?
          redirect_to admin_inventory_units_setup_index_path, alert: t("inventory.units_setup.nothing_approved")
          return
        end

        # An open drawer holds back only ingredients a sale can deduct; the
        # job checks again in case a drawer opens before it runs.
        if CashDrawerSession.open.exists?
          blocked = ::Inventory::RebaseIngredient.sold_ingredient_ids(items.map { |i| i["ingredient_id"] })
          if blocked.any?
            names = Ingredient.where(id: blocked.to_a).order(:name).pluck(:name).join(I18n.locale.to_s == "ar" ? "، " : ", ")
            redirect_to admin_inventory_units_setup_index_path, alert: t("inventory.rebase.errors.drawers_open", ingredients: names)
            return
          end
        end

        run = UnitRebaseRun.create!(user: current_user, items: items)
        ::Inventory::RebaseIngredientsJob.perform_later(run.id)
        redirect_to admin_inventory_units_setup_index_path(run: run.id),
          notice: t("inventory.units_setup.started", count: items.size)
      end

      private

      # rows[<ingredient id>][approve|unit|per_old_unit]; "unit" is a unit id,
      # or "new:<built-in name>" for a unit the company does not have yet.
      def approved_items
        rows = params.fetch(:rows, {}).permit!.to_h
        rows.filter_map do |ingredient_id, row|
          next unless ActiveModel::Type::Boolean.new.cast(row["approve"])

          n = row["per_old_unit"].to_s.tr("٠١٢٣٤٥٦٧٨٩٫", "0123456789.").strip.presence
          next if n.nil? || row["unit"].blank? || !n.match?(/\A\d+(\.\d+)?\z/)

          item = { "ingredient_id" => ingredient_id, "per_old_unit" => n }
          if row["unit"].start_with?("new:")
            item.merge("unit_name" => row["unit"].delete_prefix("new:"))
          else
            item.merge("unit_id" => row["unit"])
          end
        end
      end
    end
  end
end
