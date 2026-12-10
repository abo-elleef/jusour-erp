# frozen_string_literal: true

# The variant popup on line forms (customer invoice, credit note, vendor
# invoice): the product search also lists one "all versions" entry per family,
# and picking it opens a popup with a chip per variant (variant-picker
# controller) instead of filling the line.
module ProductVariantsHelper
  FAMILY_OPTION_PREFIX = "family:"

  def variants_enabled?
    Current.company&.feature_enabled?(:variants)
  end

  # Product options as ingredient_search_options gives them, plus one entry per
  # family placed just before its first variant. Nothing changes when the
  # feature is off or no listed product is a variant.
  def ingredient_search_options_with_families(ingredients, vendor_aliases: false)
    options = JSON.parse(ingredient_search_options(ingredients, vendor_aliases: vendor_aliases))
    data = variant_picker_data(ingredients)
    return options.to_json if data.empty?

    data.each do |family_id, family|
      ids = family[:variants].map { |v| v[:id] }
      at = options.index { |o| ids.include?(o["value"]) } || options.size
      options.insert(at, {
        "value" => "#{FAMILY_OPTION_PREFIX}#{family_id}",
        "label" => family[:name],
        "badge" => t("inventory.product_families.picker.badge", count: ids.size),
        "hint" => family[:variants].map { |v| v[:values].join(" ") }.join(" · "),
        "emphasis" => true,
        "keywords" => family[:variants].map { |v| v[:name] }.join(" ")
      })
    end
    options.to_json
  end

  # { family_id => { name:, options: [names], variants: [{ id:, name:, values:, stock: { location_id => qty } }] } }
  # for the families of the listed products, variants in option-value order.
  def variant_picker_data(ingredients)
    return {} unless variants_enabled?

    ids = ingredients.map(&:id)
    variants = Ingredient.where(id: ids).where.not(product_family_id: nil)
      .includes(:ingredient_locations, ingredient_option_values: :product_option_value).to_a
    return {} if variants.empty?

    families = ProductFamily.active.where(id: variants.map(&:product_family_id).uniq)
      .includes(product_options: :product_option_values).index_by(&:id)
    variants.group_by(&:product_family_id).each_with_object({}) do |(family_id, members), out|
      family = families[family_id]
      next unless family

      options = family.product_options.to_a
      position = options.flat_map(&:product_option_values).each_with_index.to_h { |v, i| [v.id, i] }
      rows = members.map do |variant|
        by_option = variant.ingredient_option_values.index_by(&:product_option_id)
        values = options.map { |o| by_option[o.id]&.product_option_value }
        { id: variant.id, name: variant.name,
          values: values.map { |v| v&.name || "—" },
          sort: values.map { |v| v ? position[v.id] : 9_999 },
          stock: variant.ingredient_locations.to_h { |l| [l.location_id, l.quantity_on_hand.to_f] } }
      end
      out[family_id] = { name: family.name, options: options.map(&:name),
                         variants: rows.sort_by { |r| [r[:sort], r[:name]] }.each { |r| r.delete(:sort) } }
    end
  end

  # data-* for a line form that carries the variant popup.
  def variant_picker_form_data(ingredients, row_selector:, add_selector:)
    data = variant_picker_data(ingredients)
    return {} if data.empty?

    { variant_picker_families_value: data.to_json,
      variant_picker_row_selector_value: row_selector,
      variant_picker_add_selector_value: add_selector,
      action: "searchable-select:change->variant-picker#picked" }
  end
end
