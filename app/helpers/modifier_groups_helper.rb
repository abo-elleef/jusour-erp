# frozen_string_literal: true

module ModifierGroupsHelper
  # How a group is picked from: "Pick one", "Up to 2", "Split by count".
  def modifier_group_type_label(group)
    if group.choice_type == "multi" && group.max_selections
      t("menu.modifier_groups.types.multi_up_to", count: group.max_selections)
    else
      t("menu.modifier_groups.types.#{group.choice_type}")
    end
  end

  # An option and what it adds to the price: "Double +50.00". Free ones show
  # the name alone; inactive ones carry their chip.
  def modifier_with_price(modifier)
    cents = modifier.price_adjustment_cents
    price = tag.span(signed_extra(cents), class: "tabular-nums text-gray-500") unless cents.zero?
    tag.span(safe_join([modifier.name, price, inactive_modifier_chip(modifier, css: "ms-1")].compact, " "),
             class: "whitespace-nowrap #{'text-gray-400' unless modifier.active?}")
  end

  def signed_extra(cents) = with_sign(cents.negative? ? "−" : "+", format_amount(cents.abs))

  # What one of the option costs in ingredients (per piece in a split group).
  def modifier_recipe_cost_cents(modifier)
    modifier.modifier_recipes.sum { |line| (line.base_quantity * line.ingredient.cost_per_unit_cents).round }
  end

  # For a plain count box: 25, 12.5 — no separators, so it can be typed over.
  def modifier_price_value(modifier)
    number_with_precision(modifier.price_adjustment_cents.to_i / 100.0, precision: 2, strip_insignificant_zeros: true, locale: :en, delimiter: "")
  end
end
