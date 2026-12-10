# frozen_string_literal: true

module Sales
  # Keeps a draft invoice's bundle lines in step with its bundles. Run from
  # CustomerInvoice before validation, on every save of a draft, so the lines
  # always follow the bundle and never what a form sent for them.
  #
  # Each bundle becomes one product line per product, quantity = the product's
  # quantity in the bundle × how many bundles. The bundle price is spread over
  # the products in proportion to their list price (selling price × quantity),
  # and the shares add up to the bundle price exactly.
  #
  # The line total is the exact amount; the unit price shown is that total ÷
  # quantity, rounded (same as VendorInvoiceLine). Totals, AR and the sales
  # reports all read line_total_cents.
  #
  # Where the products come from:
  #   - a bundle just added (or swapped): the bundle's current products and the
  #     products' current selling prices;
  #   - one already on the invoice: its own saved lines — per-bundle quantity
  #     and list price as saved — so a later change to the bundle never
  #     rewrites the draft, even when the rep changes the bundle quantity.
  #
  # An "any version" item (BundleItem#family_item?) becomes one line per
  # picked version, from CustomerInvoiceBundle#variant_picks, which hold the
  # units over all bundles on the row. Its price share follows the same rule.
  class BundleLines
    Component = Struct.new(:ingredient, :per_bundle_quantity, :list_price_cents, :family_id, keyword_init: true)

    POSITION_BASE = 10_000

    def self.sync(invoice) = new(invoice).sync

    # Splits total_cents into integer shares proportional to weights, by
    # largest remainder, so the shares sum to total_cents exactly. All-zero
    # weights split evenly.
    def self.split(total_cents, weights)
      return [] if weights.empty?

      weights = weights.map { |w| [w.to_r, 0].max }
      weights = Array.new(weights.size, 1r) if weights.sum.zero?
      sum = weights.sum
      raw = weights.map { |w| total_cents.to_i * w / sum }
      shares = raw.map(&:floor)
      leftover = total_cents.to_i - shares.sum
      raw.each_with_index.sort_by { |value, i| [-(value - value.floor), i] }.first(leftover).each { |_, i| shares[i] += 1 }
      shares
    end

    def initialize(invoice)
      @invoice = invoice
    end

    def sync
      @invoice.customer_invoice_bundles.each_with_index do |invoice_bundle, index|
        lines = lines_for(invoice_bundle)
        if invoice_bundle.marked_for_destruction?
          lines.each(&:mark_for_destruction)
        else
          rebuild(invoice_bundle, lines, index)
        end
      end
    end

    private

    def lines_for(invoice_bundle)
      @invoice.customer_invoice_lines.select do |line|
        target = line.association(:customer_invoice_bundle).target
        target.equal?(invoice_bundle) ||
          (invoice_bundle.persisted? && line.customer_invoice_bundle_id.present? &&
            line.customer_invoice_bundle_id == invoice_bundle.id)
      end
    end

    def rebuild(invoice_bundle, lines, bundle_index)
      count = invoice_bundle.quantity.to_i
      return if count <= 0 || invoice_bundle.bundle.nil? # quantity / bundle validations report it

      invoice_bundle.copy_from_bundle if invoice_bundle.bundle_newly_picked?

      components = components_for(invoice_bundle, lines)
      shares = self.class.split(invoice_bundle.unit_price_cents.to_i,
                                components.map { |c| c.list_price_cents.to_i * c.per_bundle_quantity })
      # A line set aside by an earlier pass is never brought back: build afresh.
      pool = lines.reject(&:marked_for_destruction?)

      components.each_with_index do |component, i|
        line = pool.find { |l| l.ingredient_id == component.ingredient.id && l.bundle_family_id.to_s == component.family_id.to_s }
        if line
          pool.delete(line)
        else
          line = @invoice.customer_invoice_lines.build(customer_invoice_bundle: invoice_bundle,
                                                       ingredient: component.ingredient,
                                                       unit: component.ingredient.unit,
                                                       bundle_family_id: component.family_id)
        end
        quantity = whole(component.per_bundle_quantity * count)
        total = shares[i] * count
        line.assign_attributes(
          quantity: quantity,
          line_total_cents: total,
          unit_price_cents: quantity.zero? ? 0 : (total.to_d / quantity.to_d).round,
          list_price_cents: component.list_price_cents.to_i,
          price_overridden: false,
          position: POSITION_BASE + (bundle_index * 100) + i
        )
      end

      pool.each(&:mark_for_destruction)
    end

    def components_for(invoice_bundle, lines)
      fixed_components(invoice_bundle, lines) + picked_components(invoice_bundle, lines)
    end

    def fixed_components(invoice_bundle, lines)
      saved_count = invoice_bundle.quantity_in_database.to_i
      fixed_lines = lines.select { |l| l.persisted? && l.bundle_family_id_in_database.blank? }
      if invoice_bundle.bundle_newly_picked? || fixed_lines.empty? || saved_count <= 0
        return invoice_bundle.bundle.bundle_items.includes(:ingredient).reject(&:family_item?).map do |item|
          Component.new(ingredient: item.ingredient, per_bundle_quantity: item.quantity.to_i,
                        list_price_cents: item.ingredient.selling_price_cents.to_i)
        end
      end

      fixed_lines.sort_by { |l| l.position_in_database.to_i }.map do |line|
        per = line.quantity_in_database.to_d / saved_count
        per = per.to_i if per.frac.zero?
        Component.new(ingredient: line.ingredient, per_bundle_quantity: per,
                      list_price_cents: line.list_price_cents_in_database || line.ingredient.selling_price_cents.to_i)
      end
    end

    # One component per picked version; per-bundle quantity may be a fraction
    # (3 of 2 bundles), the line gets the whole picked units. A version kept
    # from before keeps the list price it was saved with.
    def picked_components(invoice_bundle, lines)
      count = invoice_bundle.quantity.to_i
      picks = invoice_bundle.variant_picks.flat_map do |family_id, entry|
        (entry["picks"] || {}).map { |ingredient_id, units| [family_id, ingredient_id, units.to_i] }
      end
      return [] if picks.empty? || count <= 0

      ingredients = Ingredient.where(id: picks.map(&:second)).index_by { |i| i.id.to_s }
      picks.filter_map do |family_id, ingredient_id, units|
        ingredient = ingredients[ingredient_id]
        next if ingredient.nil? || units <= 0

        saved = lines.find do |l|
          l.persisted? && l.ingredient_id.to_s == ingredient_id && l.bundle_family_id_in_database.to_s == family_id
        end
        Component.new(ingredient: ingredient, per_bundle_quantity: Rational(units, count), family_id: family_id,
                      list_price_cents: saved&.list_price_cents_in_database || ingredient.selling_price_cents.to_i)
      end
    end

    def whole(quantity)
      quantity = quantity.to_r
      quantity.denominator == 1 ? quantity.to_i : quantity.to_d(6)
    end
  end
end
