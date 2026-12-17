# frozen_string_literal: true

# Look of the customer-facing online menu (public/menus#show, the "brand stage"
# design): category icons, prices and the small marks on item cards. The
# call-center order screen reuses the older card partials and is not styled here.
module PublicMenuHelper
  # Stroke icons, 24x24, drawn with currentColor.
  MENU_ICONS = {
    family: "M6 8a3 3 0 1 0 6 0a3 3 0 1 0-6 0M3 20a6 6 0 0 1 12 0M16 5a3 3 0 0 1 0 6M21 20a5 5 0 0 0-4-5",
    kids: "M4 12a8 8 0 1 0 16 0a8 8 0 1 0-16 0M9 14a3 3 0 0 0 6 0M9 10h.01M15 10h.01",
    fries: "M6 10l1.5 10h9L18 10zM8 10V4M11 10V3M14 10V4M16.5 10V5",
    beef: "M4 11h16M4 15h16M5 11a7 5 0 0 1 14 0M5 15v1a3 3 0 0 0 3 3h8a3 3 0 0 0 3-3v-1",
    chicken: "M14 4a6 6 0 0 1 6 6c0 3.3-2.7 5-5 5-1 0-2 .5-2.7 1.3L9 19.5a2 2 0 1 1-3-1.5 2 2 0 1 1-1.5-3l3.2-3.3C8.5 11 9 10 9 9a5 5 0 0 1 5-5z",
    drink: "M4 9h12v5a5 5 0 0 1-5 5H9a5 5 0 0 1-5-5zM16 10h2a2 2 0 0 1 0 4h-2M8 3v3M12 3v3",
    dessert: "M5 11h14l-2 9H7zM6 11a6 6 0 0 1 12 0",
    extra: "M12 5v14M5 12h14",
    meal: "M4 8h16l-1.5 12h-13zM8 8V6a4 4 0 0 1 8 0v2",
    dish: "M3 18h18M5 18a7 7 0 0 1 14 0M12 8V6M10 6h4",
    all: "M4 5h7v7H4zM13 5h7v7h-7zM4 14h7v6H4zM13 14h7v6h-7z",
    offers: "M20 12l-8 8-8-8V4h8zM8 8h.01",
    phone: "M5 4h4l2 5-2.5 1.5a11 11 0 0 0 5 5L15 13l5 2v4a2 2 0 0 1-2 2A16 16 0 0 1 3 6a2 2 0 0 1 2-2",
    chat: "M21 12a8 8 0 0 1-11.6 7.1L4 20l1-4.4A8 8 0 1 1 21 12z",
    chevron_down: "M6 9l6 6 6-6",
    plus: "M12 5v14M5 12h14",
    truck: "M3 6h11v10H3zM14 10h4l3 3v3h-7M5 18a2 2 0 1 0 4 0a2 2 0 1 0-4 0M15 18a2 2 0 1 0 4 0a2 2 0 1 0-4 0",
    bag: "M5 8h14l-1 12H6zM9 8V6a3 3 0 0 1 6 0v2",
    clock: "M3 12a9 9 0 1 0 18 0a9 9 0 1 0-18 0M12 7v5l3 2",
    pin: "M12 21s-7-6-7-12a7 7 0 0 1 14 0c0 6-7 12-7 12zM9.5 9a2.5 2.5 0 1 0 5 0a2.5 2.5 0 1 0-5 0"
  }.freeze

  # Category name → icon, first match wins. The order matters: "وجبات الأطفال"
  # is kids before it is a meal, "وجبات على السريع" is fries.
  CATEGORY_ICON_KEYWORDS = [
    [:family, %w[عائل عيل family]],
    [:kids, %w[أطفال اطفال kid child]],
    [:fries, %w[سريع بطاطس فرايز fries snack]],
    [:beef, %w[بيف برجر لحم burger beef]],
    [:chicken, %w[دجاج فراخ تشيكن chicken]],
    [:drink, %w[مشروب عصير قهوة كافيه drink juice coffee]],
    [:dessert, %w[حلو حلويات كيك dessert sweet cake]],
    [:extra, %w[إضاف اضاف صوص extra add-on addon sauce side]],
    [:meal, %w[وجب meal box combo]]
  ].freeze

  def public_menu_icon(name, size: 24, stroke: 1.8, **options)
    tag.svg(width: size, height: size, viewBox: "0 0 24 24", fill: "none", stroke: "currentColor",
            "stroke-width": stroke, "stroke-linecap": "round", "stroke-linejoin": "round",
            "aria-hidden": "true", **options) do
      tag.path(d: MENU_ICONS.fetch(name))
    end
  end

  def public_menu_category_icon_name(category)
    name = category.name.to_s.downcase
    CATEGORY_ICON_KEYWORDS.each do |icon, words|
      return icon if words.any? { |word| name.include?(word) }
    end
    :dish
  end

  # A category shows as a photo grid when at least half its items have a
  # photo, and as a compact list otherwise, so a menu without photos still
  # looks finished instead of a wall of grey boxes.
  def public_menu_photo_layout?(items)
    items.any? && items.count { |item| item.image.attached? } * 2 >= items.size
  end

  # Short brand mark for the logo tile: the first word of the company name.
  def public_menu_monogram(company)
    company.name.to_s.split.first.to_s.first(5)
  end

  # The photo at the top of the page: the first popular item with a photo,
  # else any item with one. Nil leaves the hero as text only.
  def public_menu_hero_item(top_sellers, menu_items)
    Array(top_sellers).find { |item| item.image.attached? } || menu_items.find { |item| item.image.attached? }
  end

  # Full address: the apps that read og:image ignore a bare path.
  def public_menu_share_image_url(item)
    polymorphic_url(item.image_for(:share))
  end
end
