# frozen_string_literal: true

module Public
  class MenusController < ApplicationController
    include PublicMenuScoped

    before_action :set_location_or_list_branches, only: :show

    def index
      @locations = Location.publicly_accessible.ordered
      unless @locations.one?
        @share_item = share_item
        @delivering_location_ids = DeliveryArea.active.where(location_id: @locations.map(&:id)).distinct.pluck(:location_id)
        return
      end

      @location = @locations.first
      if own_menu_domain? && request.path == menu_home_path
        load_menu
        render :show
      else
        # Keep the link's source tag (see MenuVisits::Source).
        redirect_to menu_branch_path(@location, **source_tag)
      end
    end

    def show
      load_menu
    end

    # On the restaurant's own domain only: the front page, and each branch when
    # there are several.
    def sitemap
      locations = Location.publicly_accessible.ordered.to_a
      @urls = [nil, *locations].map { |location| helpers.menu_canonical_url(location) }.uniq
      render layout: false
    end

    private

    def load_menu
      menu = Menus::ForLocation.call(location: @location, channel: :public)
      @categories = menu.categories
      @menu_items = menu.menu_items
      @combos = menu.combos
      @promos_by_item_id = menu.promos_by_item_id
      @top_seller_items = Menus::TopSellerRow.call(location: @location, channel: :public, menu_items: @menu_items)
      @branch_count = Location.publicly_accessible.count
      @accepting_orders = @location.accepting_online_orders?
      @customer_requests = customer_requests
      return unless @accepting_orders

      @delivery_areas = @location.delivery_areas.active.ordered
      @payment_methods = @location.offered_online_payment_methods
    end

    # A signed-in customer's own orders at this branch, from the server
    # (journey step 7): they survive a cleared browser, unlike the guest list.
    def customer_requests
      return [] unless current_menu_customer

      current_menu_customer.online_order_requests.where(location: @location, status: %w[pending accepted])
                           .where(created_at: 30.days.ago..).includes(:order).recent_first.limit(5)
                           .select { |req| %w[pending accepted].include?(req.customer_status) }
    end

    # A branch that closed its menu, or whose link changed: customers may have it
    # saved on their phone, so show what the restaurant does have.
    def set_location_or_list_branches
      @location = Location.publicly_accessible.find_by(slug: params[:location_slug])
      return if @location

      redirect_to menu_home_path(**source_tag)
    end

    # Keeps the link's source tag across a redirect.
    def source_tag
      params.permit(:src, :utm_source).to_h.symbolize_keys
    end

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
