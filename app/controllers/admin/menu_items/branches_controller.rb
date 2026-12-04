# frozen_string_literal: true

module Admin
  module MenuItems
    # Whether a menu item is on sale at one branch, switched from the item's
    # Details tab. The switch sits in the tab's frame and the answer is that
    # tab, so the page stays where the owner clicked. Same permission as the
    # branch's own menu page (Admin::Locations::MenuItemsController).
    class BranchesController < BaseController
      def update
        menu_item = MenuItem.find(params[:menu_item_id])
        location = policy_scope(Location).branches.find(params[:id])
        authorize location, :update?, policy_class: LocationPolicy

        row = location.location_menu_items.find_or_initialize_by(menu_item: menu_item)
        row.update!(available: ActiveModel::Type::Boolean.new.cast(params[:available]))
        notice = t(row.available? ? "admin.menu_items.show.branch_on" : "admin.menu_items.show.branch_off", branch: location.name)
        redirect_to admin_menu_item_path(menu_item), notice: notice
      end
    end
  end
end
