# frozen_string_literal: true

module Public
  class StorefrontProductsController < StorefrontBaseController
    def show
      @listing = visible_listings.find_by!(slug: params[:listing_slug])
      family_id = @listing.ingredient.product_family_id
      # Other versions of the same family are the chips, not "related".
      @related = visible_listings
        .where(ingredients: { ingredient_category_id: @listing.ingredient.ingredient_category_id })
        .where.not(id: @listing.id)
      @related = @related.where("ingredients.product_family_id IS NULL OR ingredients.product_family_id <> ?", family_id) if family_id
      @related = @related.ordered.limit(4)
      # "Save with a bundle": published bundles with this product, or any version of its family.
      items = BundleItem.where(ingredient_id: @listing.ingredient_id)
      items = items.or(BundleItem.where(product_family_id: family_id)) if family_id
      @bundles = visible_bundles.where(id: items.select(:bundle_id)).limit(4)
    end
  end
end
