# frozen_string_literal: true

module Inventory
  # Writes that put products into a ProductFamily. A variant is an ordinary
  # Ingredient, so joining a family never touches stock, batches or history —
  # only `ingredients.product_family_id` and its option values.
  module ProductVariants
    class Error < StandardError; end

    module_function

    # Make `ingredient` a variant of `family` with the given values
    # ({ option_id => value_id }; blank ids are skipped). Replaces whatever
    # family and values it had.
    def assign!(ingredient, family:, value_ids_by_option:)
      Ingredient.transaction do
        ingredient.product_family = family
        ingredient.save!

        wanted = value_ids_by_option.to_h.transform_keys(&:to_s).compact_blank
        options = family.product_options.includes(:product_option_values).index_by { |o| o.id.to_s }
        ingredient.ingredient_option_values.reload.each do |row|
          row.destroy! unless wanted[row.product_option_id.to_s] == row.product_option_value_id.to_s
        end
        kept = ingredient.ingredient_option_values.reload.map { |r| r.product_option_id.to_s }
        wanted.each do |option_id, value_id|
          next if kept.include?(option_id)

          option = options.fetch(option_id) { raise Error, "unknown option" }
          value = option.product_option_values.find { |v| v.id.to_s == value_id.to_s } || raise(Error, "unknown value")
          ingredient.ingredient_option_values.build(product_option: option, product_option_value: value)
        end
        ingredient.save!
        ingredient
      end
    end

    # Take `ingredient` out of its family: it stays an ordinary product.
    def detach!(ingredient)
      ingredient.ingredient_option_values.reset # drop unsaved picks; the save deletes saved ones
      ingredient.update!(product_family: nil)
    end

    # New variant products for `combinations` (arrays of ProductOptionValue),
    # copied from the family's first variant when it has one: units, stock
    # levels, branch access, shelf life. Without one, `category` and `unit_id`
    # are needed. Returns the created products; a combination whose name is
    # already taken by another product is reported in `skipped`.
    Result = Struct.new(:created, :skipped, keyword_init: true)

    def generate!(family:, combinations:, price_cents:, category: nil, unit_id: nil)
      template = family.template_variant
      category ||= template&.ingredient_category || family.ingredient_category
      unit_id ||= template&.unit_id
      raise Error, "category" unless category
      raise Error, "unit" unless unit_id

      taken = family.taken_combination_keys
      created = []
      skipped = []
      Ingredient.transaction do
        combinations.each do |values|
          next if taken.include?(ProductFamily.combination_key(values.map(&:id)))

          name = family.variant_name_for(values)
          if Ingredient.exists?(company_id: family.company_id, name: name)
            skipped << name
            next
          end

          ingredient = build_from(template, family: family, name: name, category: category, unit_id: unit_id,
            price_cents: price_cents)
          values.each do |value|
            ingredient.ingredient_option_values.build(product_option_id: value.product_option_id,
              product_option_value: value)
          end
          ingredient.save!
          created << ingredient
        end
      end
      Result.new(created: created, skipped: skipped)
    end

    def build_from(template, family:, name:, category:, unit_id:, price_cents:)
      attrs = {
        company_id: family.company_id, product_family: family, name: name,
        ingredient_category: category, unit_id: unit_id, item_type: "stock",
        selling_price_cents: price_cents.to_i
      }
      if template
        attrs.merge!(
          count_unit_id: template.count_unit_id,
          reorder_threshold: template.reorder_threshold,
          max_quantity: template.max_quantity,
          shelf_life_days: template.shelf_life_days,
          cost_per_unit_cents: template.cost_per_unit_cents,
          all_locations: template.all_locations
        )
      end
      ingredient = Ingredient.new(attrs)
      return ingredient unless template && template.unit_id == unit_id

      template.ingredient_units.each do |unit|
        ingredient.ingredient_units.build(unit_id: unit.unit_id, base_units_per_unit: unit.base_units_per_unit,
          purchase_unit: unit.purchase_unit, company_id: family.company_id)
      end
      template.ingredient_location_accesses.each do |access|
        ingredient.ingredient_location_accesses.build(location_id: access.location_id)
      end
      ingredient
    end

    # One selling price for every variant of the family.
    def set_price!(family, price_cents)
      Ingredient.transaction do
        family.variants.find_each { |variant| variant.update!(selling_price_cents: price_cents.to_i) }
      end
    end
  end
end
