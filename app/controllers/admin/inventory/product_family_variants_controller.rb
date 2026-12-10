# frozen_string_literal: true

module Admin
  module Inventory
    # Products in a family: add an existing product as a variant, change a
    # variant's values, or take it out (it stays an ordinary product with all
    # its stock and history).
    class ProductFamilyVariantsController < BaseController
      before_action { require_feature!(:variants) }
      before_action -> { authorize_inventory!(:manage_settings) }
      before_action :set_family

      def create
        ingredient = Ingredient.stocked.find(params.dig(:variant, :ingredient_id))
        if ingredient.product_family_id.present? && ingredient.product_family_id != @family.id
          return back alert: t("inventory.product_families.flash.in_other_family",
            name: ingredient.name, family: ingredient.product_family.name)
        end

        ::Inventory::ProductVariants.assign!(ingredient, family: @family, value_ids_by_option: value_params)
        back notice: t("inventory.product_families.flash.variant_added", name: ingredient.name)
      rescue ActiveRecord::RecordNotFound
        back alert: t("inventory.product_families.flash.pick_product")
      rescue ActiveRecord::RecordInvalid, ::Inventory::ProductVariants::Error => e
        back alert: e.respond_to?(:record) ? e.record.errors.full_messages.to_sentence : e.message
      end

      def update
        ingredient = @family.variants.find(params[:id])
        ::Inventory::ProductVariants.assign!(ingredient, family: @family, value_ids_by_option: value_params)
        back notice: t("inventory.product_families.flash.variant_updated", name: ingredient.name)
      rescue ActiveRecord::RecordInvalid, ::Inventory::ProductVariants::Error => e
        back alert: e.respond_to?(:record) ? e.record.errors.full_messages.to_sentence : e.message
      end

      def destroy
        ingredient = @family.variants.find(params[:id])
        ::Inventory::ProductVariants.detach!(ingredient)
        back notice: t("inventory.product_families.flash.variant_removed", name: ingredient.name)
      end

      private

      def set_family
        @family = ProductFamily.find(params[:product_family_id])
      end

      # values[<option id>] = <value id>
      def value_params
        params.fetch(:variant, {}).fetch(:values, {}).permit!.to_h
      end

      def back(**flash)
        redirect_to admin_inventory_product_family_path(@family), **flash
      end
    end
  end
end
