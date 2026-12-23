# frozen_string_literal: true

# What the public menu's order popup needs to know about an item. Prices here are
# only labels for the customer; the server re-prices everything (Orders::QuoteService).
module PublicOrderingHelper
  # pricing: the same config the POS customize modal uses (PosModifierHelper), so
  # the popup shows the whole item price beside every choice ("110.00", not
  # "+35.00") and keeps the header price in step with what is picked, promo
  # included. The checkout total still comes from the server's quote.
  #
  # details: true adds the photo and description for the public menu's popup
  # (the call-center screen leaves them out on purpose).
  def orderable_item_json(item, location, details: false)
    groups = item.orderable_modifier_groups
    split_counts = item.menu_item_modifier_groups.select(&:split?).to_h { |link| [link.modifier_group_id, link.split_count] }
    {
      kind: "menu_item", id: item.id, name: item.name,
      **(details ? orderable_details(item.description, item.image_for(:public_menu_large)) : {}),
      price: format_money(item.price_cents_at(location)),
      pricing: modifier_pricing_config(item, location, groups, active_promo: public_menu_active_promo(location)),
      groups: groups.map do |group|
        {
          id: group.id, name: group.display_name_for_public, required: group.required, multi: group.multi_select,
          max: group.max_selections,
          # Pieces this item spreads across the options (12: 4 hot + 8 cold).
          split: split_counts[group.id],
          modifiers: group.available_modifiers.map { |mod| { id: mod.id, name: mod.name } }
        }
      end
    }.to_json
  end

  # One promo lookup per page and branch, shared by every card's item JSON.
  def public_menu_active_promo(location)
    (@public_menu_active_promos ||= {})[location.id] ||= Menus::ActivePromo.new(location: location)
  end

  # The public menu card is the tap target when the branch takes online orders
  # (no separate Add button, like the POS register). Keyboard users get it too.
  def public_menu_card_tap_class
    " cursor-pointer select-none transition hover:border-amber-400 hover:shadow-md active:scale-[0.99] " \
      "focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-amber-700/40"
  end

  def public_menu_card_tap_attributes(item_json)
    tag.attributes(
      role: "button", tabindex: 0,
      data: { item: item_json,
              action: "click->online-order#open keydown.enter->online-order#open:prevent keydown.space->online-order#open:prevent" }
    )
  end

  # localStorage key for the orders this browser sent to one branch
  # (see recent_orders_controller.js). Shared by the menu and the status page.
  # "01060383589" -> "010•••3589": enough for the customer to recognise their
  # number on the sign-in screens, not enough for a passer-by to read it.
  def masked_phone(phone)
    phone = phone.to_s
    return phone if phone.length < 8

    "#{phone.first(3)}•••#{phone.last(4)}"
  end

  # "45–60 minutes", or "About 45 minutes" when both ends are the same.
  def expected_minutes_label(min, max)
    return if min.nil? || max.nil?

    min == max ? t("public.online_order.expected.about", min: min) : t("public.online_order.expected.range", min: min, max: max)
  end

  # See OnlineOrders::ExpectedTime; nil when the branch hasn't set the times.
  def expected_time_label(span)
    span && expected_minutes_label(span.min, span.max)
  end

  def recent_orders_storage_key(company, location)
    "online-orders:#{company.slug}:#{location.slug}"
  end

  def orderable_combo_json(combo, details: false)
    { kind: "combo", id: combo.id, name: combo.name, price: format_money(combo.price_cents), groups: [],
      **(details ? orderable_details(combo.description, nil) : {}) }.to_json
  end

  # A saved request line's options as people read them, like
  # OrderItem#modifier_labels: on a split line every choice shows its count.
  def snapshot_modifier_labels(modifiers)
    list = Array(modifiers)
    counted = list.any? { |m| m["quantity"].to_i > 1 }
    list.map { |m| counted ? "#{m['name']} ×#{m['quantity'].to_i.clamp(1..)}" : m["name"] }
  end

  private

  def orderable_details(description, image)
    { description: description.presence, image: image && url_for(image) }
  end
end
