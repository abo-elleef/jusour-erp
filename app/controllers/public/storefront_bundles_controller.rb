# frozen_string_literal: true

module Public
  # A bundle's own page on the storefront: its products, the bundle price
  # against what they cost one by one, and "Add to basket".
  class StorefrontBundlesController < StorefrontBaseController
    def show
      @bundle = visible_bundles.find_by!(slug: params[:bundle_slug])
      # Link each product to its own page when it is on the website.
      @listings_by_ingredient = visible_listings.where(ingredient_id: @bundle.bundle_items.map(&:ingredient_id))
        .index_by(&:ingredient_id)
    end
  end
end
