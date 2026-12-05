# frozen_string_literal: true

module MenuItemsHelper
  # The "Inactive" chip shown beside a modifier option wherever the admin lists
  # options. Selling screens (POS, offline, call center, online menu) never get
  # here: they leave inactive options out altogether.
  def inactive_modifier_chip(modifier, css: "ms-2")
    return if modifier.nil? || modifier.active?

    tag.span(t("menu.modifiers.inactive_badge"),
             class: "#{css} inline-flex align-middle rounded-full bg-gray-200 px-2 py-0.5 text-[11px] font-semibold text-gray-700",
             data: { inactive_modifier: modifier.id })
  end

  def menu_item_image_tag(menu_item, variant:, **options)
    attachment = menu_item.image_for(variant)
    return unless attachment

    image_tag(
      attachment,
      loading: options.delete(:loading) || "lazy",
      decoding: "async",
      **options
    )
  end

  # The unit beside a recipe quantity, to change with it: the ingredient's
  # units, the line's own selected. A unit the ingredient has since lost stays
  # in the list (and selected), so saving the quantity never swaps it unseen;
  # the line's validation then asks for a valid one.
  # With one unit there is nothing to choose: the plain chip.
  def recipe_unit_select(name, ingredient, unit, id:, form: nil)
    units = ingredient.available_units
    units += [unit] if unit.present? && !units.include?(unit)
    return recipe_unit_chip(unit) if units.size < 2

    # Not the shared input class: that one is full width and large.
    select_tag name, options_for_select(units.map { |u| [ingredient_unit_label(u), u] }, unit),
      id: id, form: form,
      aria: { label: t("admin.menu_items.recipe_unit") },
      class: "w-28 shrink-0 min-h-11 bg-gray-50 border border-gray-200 rounded-xl px-3 text-sm text-gray-900 " \
             "focus:outline-none focus:ring-2 focus:ring-amber-500/30 focus:border-amber-500"
  end

  # Food cost % past this reads as a pricing problem (a size sold at the
  # smaller size's price, an ingredient costed wrong) and is shown in red.
  FOOD_COST_WARN_PCT = 50

  # A food cost % cell's text: "43.7%", flagged past the warning line, or a dash
  # when the item sells for nothing.
  def food_cost_pct_tag(pct)
    return "—" if pct.nil?
    return "#{pct}%" if pct <= FOOD_COST_WARN_PCT

    tag.span("⚠ #{pct}%", class: "text-red-700", data: { food_cost_warning: true },
      title: t("menu.recipe_matrix.food_cost_warning", pct: FOOD_COST_WARN_PCT))
  end
end
