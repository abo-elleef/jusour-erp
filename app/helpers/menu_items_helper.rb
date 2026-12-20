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

  # [[category name, rows], ...] for rows that are, or start with, an
  # ingredient: categories in their usual order, rows in the order given.
  def group_by_ingredient_category(rows)
    rows.group_by { |row| Array.wrap(row).first.ingredient_category }
      .sort_by { |category, _| IngredientCategory.grouping_sort_key(category) }
      .map { |category, group| [category&.name.presence || t("inventory.stock_transfers.uncategorized"), group] }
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
  # when the item sells for nothing. warn_pct is a branch's own target where
  # the line is about one branch (Location#food_cost_target_pct).
  def food_cost_pct_tag(pct, warn_pct: FOOD_COST_WARN_PCT)
    return "—" if pct.nil?
    return "#{pct}%" if pct <= warn_pct

    tag.span("⚠ #{pct}%", class: "text-red-700", data: { food_cost_warning: true },
      title: t("menu.recipe_matrix.food_cost_warning", pct: food_cost_target_label(warn_pct)))
  end

  # One [location, price, food cost % tag] per branch selling the item: that
  # branch's price plus extra_cents (the chosen options' prices), against the
  # branch's own target. Sold nowhere: one line with no location, the base
  # price against the general warning line.
  def branch_food_costs(cost_cents, branch_rows, base_price_cents:, extra_cents: 0)
    (branch_rows.presence || [[nil, base_price_cents]]).map do |location, price_cents|
      price_cents = price_cents.to_i + extra_cents.to_i
      pct = price_cents.positive? ? (cost_cents.to_f / price_cents * 100).round(1) : nil
      warn = location ? { warn_pct: location.food_cost_target_pct } : {}
      [location, price_cents, food_cost_pct_tag(pct, **warn)]
    end
  end

  # The price and food cost % cells of a matrix or option row, a line per
  # branch so the two cells line up; the branch name leads the price.
  def branch_price_lines(costs)
    safe_join(costs.map do |location, price_cents, _|
      tag.span(class: "block", data: { branch: location&.id }) do
        safe_join([(tag.span(location.name, class: "me-1.5 text-xs font-normal text-gray-500") if location),
                   format_amount(price_cents)].compact, " ")
      end
    end)
  end

  def branch_food_cost_lines(costs)
    safe_join(costs.map { |location, _, pct| tag.span(pct, class: "block", data: { branch: location&.id }) })
  end

  # "30" for 30.0, "32.5" for 32.5.
  def food_cost_target_label(pct)
    number_with_precision(pct, precision: 2, strip_insignificant_zeros: true)
  end
end
