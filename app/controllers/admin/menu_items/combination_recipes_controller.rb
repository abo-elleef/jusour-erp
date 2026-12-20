# frozen_string_literal: true

module Admin
  module MenuItems
    # One row of a menu item's recipe matrix: "Double · Spicy uses …", edited
    # inside its open row on the item's Recipe tab. Every action answers with
    # that tab, the row still open; the forms sit in the tab's frame, so the
    # page stays where the owner clicked.
    #
    # An automatic row has no saved recipe. Its first change saves one,
    # starting from what the row used (the item recipe plus the options' own
    # recipes), with the change applied — so there is no separate
    # "customise" step.
    class CombinationRecipesController < BaseController
      before_action :set_menu_item
      before_action :set_combination_recipe, only: %i[edit copy destroy]

      # Save an automatic row as its own recipe, with one change: a line's new
      # quantity or a new line (line[...]), or a line left out (remove_ingredient_id).
      def create
        authorize @menu_item, :update?
        matrix = ::Inventory::RecipeMatrix.new(@menu_item)
        row = matrix.row_for_key(params[:modifier_ids])
        return redirect_to(admin_menu_item_path(@menu_item, tab: "recipe", edit: 1), alert: t("menu.recipe_matrix.unknown_row")) unless row

        error = nil
        CombinationRecipe.transaction do
          recipe = row.combination || @menu_item.combination_recipes.create!(modifier_ids: row.key).tap do |created|
            matrix.starting_quantities(row.choices.filter_map(&:modifier)).each do |ingredient, quantity|
              created.lines.create!(ingredient: ingredient, quantity: quantity)
            end
          end
          error = apply_change(recipe)
          raise ActiveRecord::Rollback if error
        end
        redirect_to recipe_tab_path(row.key), **(error ? { alert: error } : { notice: t("menu.recipe_matrix.saved") })
      end

      # The row is edited on the Recipe tab now; old links open it there.
      def edit
        authorize @menu_item, :update?
        redirect_to recipe_tab_path(@combination_recipe.modifier_ids, scroll: true)
      end

      # Replace this row's lines with another custom row's — Triple from Double, say.
      def copy
        authorize @menu_item, :update?
        source = @menu_item.combination_recipes.find(params[:source_id])
        CombinationRecipe.transaction do
          @combination_recipe.lines.destroy_all
          source.lines.each do |line|
            @combination_recipe.lines.create!(ingredient_id: line.ingredient_id, quantity: line.quantity, unit_id: line.unit_id)
          end
        end
        redirect_to recipe_tab_path(@combination_recipe.modifier_ids), notice: t("menu.recipe_matrix.copied")
      end

      # Back to automatic: the row uses the item recipe plus the options' own again.
      def destroy
        authorize @menu_item, :update?
        @combination_recipe.destroy!
        redirect_to recipe_tab_path(@combination_recipe.modifier_ids), notice: t("menu.recipe_matrix.reset_done")
      end

      private

      def set_menu_item
        @menu_item = MenuItem.find(params[:menu_item_id])
      end

      def set_combination_recipe
        @combination_recipe = @menu_item.combination_recipes.find(params[:id])
      end

      # The one change an automatic row's form carries; the error text, if any.
      def apply_change(recipe)
        if params[:remove_ingredient_id].present?
          recipe.lines.find_by(ingredient_id: params[:remove_ingredient_id])&.destroy!
          return nil
        end
        return nil if params[:line].blank?

        attrs = params.require(:line).permit(:ingredient_id, :quantity, :unit)
        line = recipe.lines.find_or_initialize_by(ingredient_id: attrs[:ingredient_id])
        line.quantity = attrs[:quantity]
        line.unit = attrs[:unit] if attrs.key?(:unit)
        line.save ? nil : line.errors.full_messages.to_sentence
      end

      # scroll: a whole-page visit, brought down to the matrix; the forms on
      # the tab post inside its frame and keep their place without it.
      def recipe_tab_path(key, scroll: false)
        admin_menu_item_path(@menu_item, tab: "recipe", open: CombinationRecipe.key_for(key).join(","),
                                         at: (scroll ? "recipe-matrix" : nil))
      end
    end
  end
end
