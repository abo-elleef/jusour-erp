# frozen_string_literal: true

module Admin
  module MenuItems
    # The item's own recipe lines, edited on the show page's Recipe tab. Each
    # action answers with that tab; the forms sit in its Turbo frame, so the
    # page stays where the owner clicked.
    class RecipesController < BaseController
      before_action :set_menu_item

      def create
        authorize @menu_item, :update?
        @recipe = @menu_item.recipes.build(recipe_params)
        if @recipe.save
          redirect_to recipe_tab_path, notice: t("flash.recipe.added")
        else
          redirect_to recipe_tab_path, alert: @recipe.errors.full_messages.to_sentence
        end
      end

      # The quantity and its unit; another ingredient is a new line.
      def update
        authorize @menu_item, :update?
        recipe = @menu_item.recipes.find(params[:id])
        typed = params.require(:recipe).permit(:quantity_used, :unit)
        result = ::Inventory::SharedRecipeLineUpdate.call(menu_item: @menu_item, line: recipe, quantity: typed[:quantity_used], unit: typed[:unit])
        if !result.ok?
          redirect_to recipe_tab_path, alert: result.errors.to_sentence
        elsif result.count > 1
          redirect_to recipe_tab_path, notice: t("flash.recipe.updated_in", count: result.count)
        else
          redirect_to recipe_tab_path, notice: t("flash.recipe.updated")
        end
      end

      def destroy
        authorize @menu_item, :update?
        @menu_item.recipes.find(params[:id]).destroy
        redirect_to recipe_tab_path, notice: t("flash.recipe.removed")
      end

      private

      def set_menu_item
        @menu_item = MenuItem.find(params[:menu_item_id])
      end

      def recipe_params
        params.require(:recipe).permit(:ingredient_id, :quantity_used, :unit)
      end

      def recipe_tab_path
        admin_menu_item_path(@menu_item, tab: "recipe", edit: 1)
      end
    end
  end
end
