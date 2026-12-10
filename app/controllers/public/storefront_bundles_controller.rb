# frozen_string_literal: true

module Public
  # A bundle's own page on the storefront: its products, the bundle price
  # against what they cost one by one, and "Add to basket".
  class StorefrontBundlesController < StorefrontBaseController
    def show
      @bundle = visible_bundles.find_by!(slug: params[:bundle_slug])
      # Link each product to its own page when it is on the website.
      @listings_by_ingredient = visible_listings.where(ingredient_id: @bundle.bundle_items.filter_map(&:ingredient_id))
        .index_by(&:ingredient_id)
      # "Any version" items: the visitor picks which versions, from the active
      # products of the family, in option order.
      @family_choices = @bundle.bundle_items.select(&:family_item?).to_h do |item|
        variants = item.product_family.sellable_variants
          .includes(ingredient_option_values: :product_option_value, product_family: :product_options).to_a
          .sort_by { |v| [v.variant_values.map { |value| value&.position || 9_999 }, v.name] }
        [item.id, variants]
      end
    end
  end
end
