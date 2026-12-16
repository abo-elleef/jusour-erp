# frozen_string_literal: true

module Admin
  module Inventory
    class SupplierIngredientsController < BaseController
      before_action :set_ingredient
      before_action :set_supplier_link, only: %i[update destroy]

      def create
        authorize_inventory!(:manage_settings)
        @supplier_link = @ingredient.supplier_ingredients.build(supplier_ingredient_params)
        if @supplier_link.save
          redirect_to edit_admin_inventory_ingredient_path(@ingredient), notice: t("flash.supplier_ingredient.assigned")
        else
          redirect_to edit_admin_inventory_ingredient_path(@ingredient),
                      alert: @supplier_link.errors.full_messages.to_sentence
        end
      end

      def update
        authorize_inventory!(:manage_settings)
        if @supplier_link.update(supplier_ingredient_params)
          redirect_to edit_admin_inventory_ingredient_path(@ingredient), notice: t("flash.supplier_ingredient.updated")
        else
          redirect_to edit_admin_inventory_ingredient_path(@ingredient),
                      alert: @supplier_link.errors.full_messages.to_sentence
        end
      end

      def destroy
        authorize_inventory!(:manage_settings)
        @supplier_link.destroy
        redirect_to edit_admin_inventory_ingredient_path(@ingredient), notice: t("flash.supplier_ingredient.removed")
      end

      private

      def set_ingredient
        @ingredient = Ingredient.find(params[:ingredient_id])
      end

      def set_supplier_link
        @supplier_link = @ingredient.supplier_ingredients.find(params[:id])
      end

      def supplier_ingredient_params
        permitted = params.require(:supplier_ingredient).permit(
          :supplier_id, :price_dollars, :preferred, :vendor_product_name, :vendor_sku
        )
        dollars = permitted.delete(:price_dollars)
        if inventory_policy.edit_costs?
          permitted[:price_cents] = ::Inventory::UnitCost.from_form(dollars, @supplier_link&.price_cents)
        elsif @supplier_link.nil?
          # The form never showed a price: start from the product's own cost,
          # which is what it prefills for those who do see one.
          permitted[:price_cents] = @ingredient.cost_per_unit_cents
        end
        permitted
      end
    end
  end
end
