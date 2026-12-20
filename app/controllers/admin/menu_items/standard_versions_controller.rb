# frozen_string_literal: true

module Admin
  module MenuItems
    # Which version of the item (Single, Not spicy) the Recipe tab shows first
    # and compares the others with. Changes no recipe and no stock.
    class StandardVersionsController < BaseController
      def update
        menu_item = MenuItem.find(params[:menu_item_id])
        authorize menu_item, :update?
        ids = Array(params[:modifier_ids]).map(&:to_s)
        MenuItemModifierGroup.transaction do
          menu_item.menu_item_modifier_groups.includes(modifier_group: :modifiers).each do |attachment|
            chosen = attachment.modifier_group.modifiers.find { |modifier| ids.include?(modifier.id) }
            attachment.update!(standard_modifier: chosen)
          end
        end
        redirect_to admin_menu_item_path(menu_item, tab: "recipe"), notice: t("menu.recipe_versions.standard_saved")
      end
    end
  end
end
