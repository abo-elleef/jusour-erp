# frozen_string_literal: true

# What search engines read on the public menu and the storefront: main
# addresses, titles, descriptions and schema.org data. The data only repeats
# what the page itself shows.
module SearchListingHelper
  MENU_DESCRIPTION_CATEGORIES = 5

  # One main address per menu, whichever way the visitor came: the restaurant's
  # own domain when connected, without ?src= tags. An only branch is the front page.
  def menu_canonical_url(location = nil)
    return request.base_url + (location ? menu_branch_path(location) : menu_home_path) if @company.menu_domain.blank?

    location = nil if location && only_public_branch?(location)
    location ? @company.menu_domain_url(location) : "#{@company.menu_domain_url}/"
  end

  # The branch's name only tells branches apart; an only branch is just the restaurant.
  def menu_search_name(location)
    only_public_branch?(location) ? @company.name : "#{@company.name} #{location.name}"
  end

  def menu_search_description(location, categories)
    names = categories.first(MENU_DESCRIPTION_CATEGORIES).map(&:name)
    parts = [if names.any?
               t("public.menu.search.description", name: menu_search_name(location), categories: names.join(t("public.menu.search.separator")))
             else
               t("public.menu.search.title", name: menu_search_name(location))
             end]
    parts << location.address.squish if location.address.present?
    parts << t("public.menu.search.order_online") if location.online_ordering_enabled?
    parts.join(" · ").truncate(200)
  end

  # No opening hours: the branch only stores its online-order hours.
  def menu_structured_data(location:, categories:, menu_items:, combos:, image_url: nil)
    items = menu_items.group_by(&:category_id)
    sections = categories.map do |category|
      menu_section(category.name, items.fetch(category.id, []).map { |item| [item, item.price_cents_at(location)] })
    end
    sections << menu_section(t("actions.combo"), combos.map { |combo| [combo, combo.price_cents] }) if combos.any?

    {
      "@context": "https://schema.org",
      "@type": "Restaurant",
      name: menu_search_name(location),
      url: menu_canonical_url(location),
      image: image_url,
      telephone: location.phone.presence,
      address: location.address.presence&.squish,
      hasMenu: { "@type": "Menu", url: menu_canonical_url(location), hasMenuSection: sections }
    }.compact
  end

  # Storefront pages opened by the /s/:slug path or the subdomain name the
  # company's own domain as the main address, once it is connected.
  def storefront_canonical_url(url)
    return url if @storefront.custom_domain_url.blank?

    path = URI.parse(url).path.delete_prefix("/s/#{@company.slug}")
    "#{@storefront.custom_domain_url}#{path.presence || "/"}"
  end

  # Nil without a public price: Google rejects a product that has no offer.
  # No availability: the site does not check stock.
  def product_structured_data(name:, price_cents:, url:, description: nil, image_url: nil, sku: nil)
    return unless @storefront.show_prices? && price_cents.to_i.positive?

    {
      "@context": "https://schema.org",
      "@type": "Product",
      name: name,
      description: description.presence,
      image: image_url,
      sku: sku.presence,
      offers: { "@type": "Offer", url: url, **structured_price(price_cents) }
    }.compact
  end

  # Only on the client's own address: on the shared one it would prove nothing.
  def google_verification_tag(own_address:)
    code = @company.google_site_verification
    tag.meta(name: "google-site-verification", content: code) if own_address && code.present?
  end

  def structured_data_tag(data)
    return if data.blank?

    # json_escape: a name holding "</script>" stays text.
    tag.script(json_escape(data.to_json).html_safe, type: "application/ld+json") # rubocop:disable Rails/OutputSafety
  end

  private

  def menu_section(name, priced_records)
    {
      "@type": "MenuSection",
      name: name,
      hasMenuItem: priced_records.map do |record, price_cents|
        {
          "@type": "MenuItem",
          name: record.name,
          description: record.description.presence,
          offers: { "@type": "Offer", **structured_price(price_cents) }
        }.compact
      end
    }
  end

  def structured_price(cents)
    { price: format("%.2f", cents / 100.0), priceCurrency: @company.currency }
  end
end
