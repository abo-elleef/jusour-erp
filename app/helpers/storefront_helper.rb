# frozen_string_literal: true

module StorefrontHelper
  # The storefront's brand as CSS variables. Every value is re-checked here
  # (colors against a strict hex pattern, the font against the fixed list) so
  # nothing from the database reaches the stylesheet unvalidated.
  def storefront_theme_css(storefront)
    primary = storefront_safe_color(storefront.primary_color, "#b45309")
    accent = storefront_safe_color(storefront.accent_color, "#1c1917")
    rules = [
      "--sf-primary: #{primary}",
      "--sf-on-primary: #{Storefront.text_color_on(primary)}",
      "--sf-accent: #{accent}",
      "--sf-on-accent: #{Storefront.text_color_on(accent)}"
    ]
    css = ":root { #{rules.join('; ')}; }"
    family = Storefront::FONTS[storefront.font]
    css += %( body { font-family: "#{family}", ui-sans-serif, system-ui, sans-serif; }) if family
    tag.style(css.html_safe) # rubocop:disable Rails/OutputSafety -- built only from validated values above
  end

  # "Recommended 1600 × 600 px …" for an upload field, from Storefront::IMAGE_GUIDES.
  def storefront_image_hint(slot, **options)
    width, height = Storefront::IMAGE_GUIDES.fetch(slot.to_s)
    t("sales.storefront.image_hints.#{slot}", size: "#{width} × #{height}", **options)
  end

  # localStorage keys for the visitor's basket and their sent orders, one set
  # per company (two storefronts on one domain never share a basket).
  def storefront_basket_key = "storefront-basket:#{@company.id}"
  def storefront_recent_orders_key = "storefront-orders:#{@company.id}"

  # Once per request: the layout and every product card ask.
  def storefront_taking_orders?
    return @storefront_taking_orders if defined?(@storefront_taking_orders)

    @storefront_taking_orders = @storefront.taking_orders?
  end

  # Add-to-basket buttons and the basket link show only when the storefront takes
  # orders and the product has a price.
  def storefront_buyable?(listing)
    storefront_taking_orders? && listing.price_cents.to_i.positive?
  end

  def storefront_header_dark?
    @storefront&.header_style == "dark"
  end

  # A category's public name: its storefront row's title in the visitor's
  # language, or the inventory name. @storefront_categories is loaded once per
  # request by Public::StorefrontBaseController.
  # How many versions of a listing's family are on the site (1 when it has none):
  # the grid shows one card per family, marked "N options".
  def storefront_family_size(listing)
    family_id = listing.ingredient.product_family_id
    return 1 if family_id.nil?

    @storefront_family_sizes ||= StorefrontListing.visible.where.not(ingredients: { product_family_id: nil })
      .group("ingredients.product_family_id").count
    @storefront_family_sizes.fetch(family_id, 1)
  end

  # The same family's listings on the site, in option order, for the chips on
  # a product page. Empty for a product without a family.
  def storefront_family_listings(listing)
    family_id = listing.ingredient.product_family_id
    return [] if family_id.nil?

    StorefrontListing.visible.where(ingredients: { product_family_id: family_id })
      .includes(ingredient: { ingredient_option_values: :product_option_value, product_family: :product_options })
      .to_a.sort_by { |l| [l.ingredient.variant_values.map { |v| v&.position || 9_999 }, l.ingredient.name] }
  end

  def storefront_category_name(category)
    StorefrontCategory.display_name(category, @storefront_categories&.[](category.id))
  end

  def storefront_category_for(category)
    @storefront_categories&.[](category.id)
  end

  private

  def storefront_safe_color(value, fallback)
    value.to_s.downcase.match?(Storefront::HEX_COLOR) ? value.to_s.downcase : fallback
  end
end
