# frozen_string_literal: true

module Admin
  module Inventory
    # Grouping page: suggested product families made from products that already
    # exist ("Parion A1", "Parion A2" …), for the owner to check, edit and
    # approve. Approving only links the products to a family — their stock,
    # prices and history stay exactly as they are.
    class VariantGroupingController < BaseController
      before_action { require_feature!(:variants) }
      before_action -> { authorize_inventory!(:manage_settings) }

      TABS = %w[active inactive].freeze

      # Two tabs: groups with at least two active products (the default), and
      # the rest, which are mostly old inactive products.
      def index
        all = ::Inventory::VariantGroupingProposal.call(
          ingredients: Ingredient.stocked.where(product_family_id: nil).order(:name)
        )
        @tab = TABS.include?(params[:tab]) ? params[:tab] : TABS.first
        @tab_counts = { "active" => all.count(&:active?), "inactive" => all.count { |p| !p.active? } }
        @proposals = all.select { |p| p.active? == (@tab == "active") }
        @family_count = ProductFamily.count
      end

      def create
        approved = params.fetch(:groups, {}).permit!.to_h.select { |_key, g| g["approve"] == "1" }
        if approved.empty?
          return redirect_to admin_inventory_variant_grouping_index_path(tab: return_tab), alert: t("inventory.variant_grouping.nothing_approved")
        end

        done = []
        failed = []
        approved.each_value do |group|
          family = apply_group(group)
          done << family.name
        rescue ActiveRecord::RecordInvalid, ActiveRecord::RecordNotFound, ::Inventory::ProductVariants::Error => e
          message = e.respond_to?(:record) && e.record ? e.record.errors.full_messages.to_sentence : e.message
          failed << "#{group['family_name']}: #{message}"
        end

        flash[:notice] = t("inventory.variant_grouping.done", count: done.size, names: done.join(", ")) if done.any?
        flash[:alert] = failed.join(" · ") if failed.any?
        redirect_to admin_inventory_variant_grouping_index_path(tab: return_tab)
      end

      private

      def return_tab
        params[:tab] if TABS.drop(1).include?(params[:tab])
      end

      # One approved group in one transaction: find or make the family and its
      # option, add the values, link each ticked product with its value.
      def apply_group(group)
        family_name = group["family_name"].to_s.squish
        option_name = group["option_name"].to_s.squish
        members = group.fetch("members", {}).select { |_id, m| m["include"] == "1" }
        raise ::Inventory::ProductVariants::Error, t("inventory.variant_grouping.needs_option_name") if option_name.blank?
        raise ::Inventory::ProductVariants::Error, t("inventory.variant_grouping.needs_two") if members.size < 2

        ProductFamily.transaction do
          ingredients = Ingredient.stocked.where(id: members.keys, product_family_id: nil).index_by(&:id)
          raise ActiveRecord::RecordNotFound if ingredients.size != members.size

          family = ProductFamily.where("lower(name) = ?", family_name.downcase).first ||
            ProductFamily.create!(name: family_name, ingredient_category: common_category(ingredients.values))
          option = family.product_options.where("lower(name) = ?", option_name.downcase).first ||
            family.product_options.create!(name: option_name)
          option.add_values!(members.values.map { |m| m["value"] })
          values = option.product_option_values.reload.index_by { |v| v.name.downcase }

          members.each do |ingredient_id, member|
            value = values.fetch(member["value"].to_s.squish.downcase) do
              raise ::Inventory::ProductVariants::Error, t("inventory.variant_grouping.needs_value")
            end
            ::Inventory::ProductVariants.assign!(ingredients.fetch(ingredient_id), family: family,
              value_ids_by_option: { option.id => value.id })
          end
          family
        end
      end

      def common_category(ingredients)
        ingredients.map(&:ingredient_category).tally.max_by { |_c, n| n }&.first
      end
    end
  end
end
