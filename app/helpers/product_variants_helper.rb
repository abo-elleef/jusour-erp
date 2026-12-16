# frozen_string_literal: true

# The variant popup on line forms (customer invoice, credit note, vendor
# invoice): the product search also lists one "all versions" entry per family,
# and picking it opens a popup with a chip per variant (variant-picker
# controller) instead of filling the line.
module ProductVariantsHelper
  FAMILY_OPTION_PREFIX = ProductFamily::OPTION_PREFIX

  def variants_enabled?
    Current.company&.feature_enabled?(:variants)
  end

  # Product options as ingredient_search_options gives them, plus one entry per
  # family placed just before its first variant. Nothing changes when the
  # feature is off or no listed product is a variant.
  def ingredient_search_options_with_families(ingredients, vendor_aliases: false, codes: false)
    options = JSON.parse(ingredient_search_options(ingredients, vendor_aliases: vendor_aliases, codes: codes))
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
      variant_picker_pick_labels_value: { choose: t("inventory.product_families.picker.choose", name: "%{name}") }.to_json,
      action: "searchable-select:change->variant-picker#picked customer-invoice-lines:bundle-updated->variant-picker#refreshRow" }
  end

  # The bundle form's product picker: every product, plus "<family> (any)" for
  # each active family when variants are on, placed before its first version.
  def bundle_item_search_options(ingredients)
    options = JSON.parse(ingredient_search_options(ingredients))
    return options.to_json unless variants_enabled?

    ProductFamily.active.ordered.includes(:variants).each do |family|
      ids = family.variants.map(&:id)
      next if ids.empty?

      at = options.index { |o| ids.include?(o["value"]) } || options.size
      options.insert(at, {
        "value" => "#{FAMILY_OPTION_PREFIX}#{family.id}",
        "label" => t("sales.bundles.any_variant", name: family.name),
        "badge" => t("inventory.product_families.picker.badge", count: ids.size),
        "emphasis" => true,
        "keywords" => family.variants.map(&:name).join(" ")
      })
    end
    options.to_json
  end

  # Selling prices for the bundle form's list price: products, and each
  # family at its usual price under its "family:<id>" value.
  def bundle_item_selling_prices(ingredients)
    prices = ingredients.to_h { |i| [i.id, (i.selling_price_cents.to_i / 100.0).round(2)] }
    return prices unless variants_enabled?

    ProductFamily.active.find_each do |family|
      prices["#{FAMILY_OPTION_PREFIX}#{family.id}"] = (family.reference_price_cents / 100.0).round(2)
    end
    prices
  end

  # Where a bundle item links: its product, or its family's page.
  def bundle_item_path(item)
    item.family_item? ? admin_inventory_product_family_path(item.product_family_id) : admin_inventory_ingredient_path(item.ingredient_id)
  end

  # What a bundle row needs to pick versions: for each "any version" item, the
  # family and its units per bundle, keyed for the lines controller's bundle data.
  def bundle_variant_families(bundle_items)
    bundle_items.select(&:family_item?).map do |item|
      { id: item.product_family_id, name: item.product_family&.name, per: item.quantity.to_i }
    end
  end
end
