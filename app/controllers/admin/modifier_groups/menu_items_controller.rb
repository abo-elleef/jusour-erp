# frozen_string_literal: true

module Admin
  module ModifierGroups
    # The group's Menu items tab: put the group on an item, change the item's
    # piece count (split groups), take it off. The same links the item's own
    # Options tab ticks.
    class MenuItemsController < BaseController
      before_action :set_modifier_group

      def create
        menu_item = MenuItem.find_by(id: params[:menu_item_id])
        return back(alert: t("flash.modifier_group.pick_item")) if menu_item.nil?

        authorize menu_item, :update?
        link = @modifier_group.menu_item_modifier_groups.find_or_initialize_by(menu_item: menu_item)
        link.split_count = params[:split_count].presence
        return back(alert: errors_of(link)) unless link.save

        ModifierGroup.sync_item_order!([menu_item.id])
        back(notice: t("flash.modifier_group.item_added", name: menu_item.name))
      end

      def update
        link = find_link
        if link.update(split_count: params[:split_count].presence)
          back(notice: t("flash.modifier_group.item_saved", name: link.menu_item.name))
        else
          back(alert: errors_of(link))
        end
      end

      def destroy
        link = find_link
        link.destroy!
        back(notice: t("flash.modifier_group.item_removed", name: link.menu_item.name))
      end

      private

      def set_modifier_group
        @modifier_group = ModifierGroup.find(params[:modifier_group_id])
      end

      def find_link
        link = @modifier_group.menu_item_modifier_groups.find_by!(menu_item_id: params[:id])
        authorize link.menu_item, :update?
        link
      end

      def errors_of(link) = "#{link.menu_item.name}: #{link.errors.full_messages.to_sentence}"

      def back(**flash)
        redirect_to admin_modifier_group_path(@modifier_group, tab: "items"), **flash, status: :see_other
      end
    end
  end
end
