# frozen_string_literal: true

module Public
  class MenusController < ApplicationController
    include PublicMenuScoped

    before_action :set_location, only: :show

    def index
      @locations = Location.publicly_accessible.ordered
      unless @locations.one?
        @share_item = share_item
        return
      end

      # Keep the link's source tag (see MenuVisits::Source).
      redirect_to public_menu_path(company_slug: @company.slug, location_slug: @locations.first.slug,
                                   **params.permit(:src, :utm_source).to_h.symbolize_keys)
    end

    def show
      menu = Menus::ForLocation.call(location: @location, channel: :public)
      @categories = menu.categories
      @menu_items = menu.menu_items
      @combos = menu.combos
      @promos_by_item_id = menu.promos_by_item_id
      @top_seller_items = Menus::TopSellerRow.call(location: @location, channel: :public, menu_items: @menu_items)
      @branch_count = Location.publicly_accessible.count
      @accepting_orders = @location.accepting_online_orders?
      return unless @accepting_orders

      @delivery_areas = @location.delivery_areas.active.ordered
      @payment_methods = @location.offered_online_payment_methods
    end

    private

    # The dish whose photo stands for the branch list when its link is shared:
    # from the first branch that has one.
    def share_item
      @locations.lazy.filter_map do |location|
        MenuItem.available_at_location(location)
          .where(category_id: Category.shown_on(:public).select(:id))
          .joins(:image_attachment).ordered.first
      end.first
    end
  end
end
