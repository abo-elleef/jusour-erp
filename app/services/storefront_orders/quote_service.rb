# frozen_string_literal: true

module StorefrontOrders
  # Prices a storefront basket on the server. The browser only sends listing ids
  # and quantities; every price comes from the product (Ingredient#selling_price_cents,
  # the same list price a rep's invoice line starts from), per the product's own
  # unit. A product without a price can't be bought online.
  class QuoteService
    MAX_LINES = 50
    MAX_QUANTITY = 9_999

    Result = Struct.new(:lines, :errors, :subtotal_cents, :delivery_fee_cents, :delivery_fee_discount_cents, keyword_init: true) do
      def ok? = errors.empty? && lines.any?
      def total_cents = subtotal_cents + delivery_fee_cents

      # What the request keeps: the prices in force when the customer sent it.
      def snapshot
        { "lines" => lines, "subtotal_cents" => subtotal_cents,
          "delivery_fee_cents" => delivery_fee_cents,
          "delivery_fee_discount_cents" => delivery_fee_discount_cents, "total_cents" => total_cents }
      end
    end

    def self.call(...) = new(...).call

    # items: [{ "listing_id" =>, "quantity" => }]
    def initialize(storefront:, items:, delivery_fee_cents: 0, delivery_fee_discount_cents: 0)
      @storefront = storefront
      @items = Array(items).first(MAX_LINES)
      @delivery_fee_cents = delivery_fee_cents.to_i
      @delivery_fee_discount_cents = delivery_fee_discount_cents.to_i
    end

    def call
      errors = []
      wanted = merged_items
      # Bundles ride in the same basket, keyed "bundle:<id>" (Bundle#basket_key).
      wanted_bundles, wanted = wanted.partition { |key, _| key.start_with?(Bundle::BASKET_PREFIX) }.map(&:to_h)
      listings = StorefrontListing.visible.includes(:ingredient).where(id: wanted.keys.grep(UUID)).index_by(&:id)

      lines = wanted.filter_map do |listing_id, quantity|
        listing = listings[listing_id]
        if listing.nil? || !@storefront.show_prices? || listing.price_cents.to_i <= 0
          errors << { "listing_id" => listing_id, "error" => "unavailable" }
          next
        end
        if quantity <= 0 || quantity > MAX_QUANTITY
          errors << { "listing_id" => listing_id, "error" => "bad_quantity" }
          next
        end

        ingredient = listing.ingredient
        {
          "listing_id" => listing.id, "ingredient_id" => ingredient.id,
          "name" => listing.display_title, "unit" => ingredient.unit, "unit_label" => listing.unit_label,
          "quantity" => quantity, "unit_price_cents" => listing.price_cents,
          "line_total_cents" => listing.price_cents * quantity
        }
      end

      lines += bundle_lines(wanted_bundles, errors)

      Result.new(lines: lines, errors: errors, subtotal_cents: lines.sum { |l| l["line_total_cents"] },
                 delivery_fee_cents: lines.any? ? @delivery_fee_cents : 0,
                 delivery_fee_discount_cents: lines.any? ? @delivery_fee_discount_cents : 0)
    end

    private

    UUID = /\A\h{8}-\h{4}-\h{4}-\h{4}-\h{12}\z/

    # A bundle line carries bundle_id instead of ingredient_id; ConvertService
    # turns it into a CustomerInvoiceBundle at the price quoted here. A bundle
    # with "any version" items carries the visitor's picks in its basket key
    # (Bundle.basket_key_with_picks): units per bundle, so the same bundle with
    # other versions is its own line. variant_picks holds them for the whole line.
    def bundle_lines(wanted, errors)
      parsed = wanted.to_h { |key, _| [key, Bundle.parse_basket_key(key)] }
      ids = parsed.values.filter_map { |entry| entry&.first }.grep(UUID)
      bundles = if @storefront.show_prices?
                  Bundle.storefront_visible.includes(bundle_items: [:ingredient, { product_family: :variants }])
                    .where(id: ids).index_by(&:id)
                else
                  {}
                end

      wanted.filter_map do |key, quantity|
        bundle_id, picks = parsed[key]
        bundle = bundles[bundle_id]
        if bundle.nil?
          errors << { "listing_id" => key, "error" => "unavailable" }
          next
        end
        if quantity <= 0 || quantity > MAX_QUANTITY
          errors << { "listing_id" => key, "error" => "bad_quantity" }
          next
        end
        variant_picks = picks_by_family(bundle, picks)
        if variant_picks.nil?
          errors << { "listing_id" => key, "error" => "unavailable" }
          next
        end

        items = bundle_items_shown(bundle, variant_picks)
        {
          "listing_id" => key, "bundle_id" => bundle.id, "name" => bundle.display_name,
          "contents" => items.map { |item| "#{item["quantity"]} × #{item["name"]}" }.join(" + "),
          # One entry per product, shown one per line under the bundle.
          "items" => items,
          "variant_picks" => variant_picks.transform_values { |per| per.transform_values { |units| units * quantity } },
          "unit" => nil, "unit_label" => nil,
          "quantity" => quantity, "unit_price_cents" => bundle.price_cents,
          "line_total_cents" => bundle.price_cents * quantity
        }
      end
    end

    # { family_id => { ingredient_id => units per bundle } }, or nil when the
    # picks don't fill every "any version" item exactly with its own versions.
    def picks_by_family(bundle, picks)
      family_items = bundle.bundle_items.select(&:family_item?)
      return(picks.empty? ? {} : nil) if family_items.empty?

      left = picks.dup
      result = family_items.to_h do |item|
        ids = item.product_family.variants.select(&:active?).map(&:id)
        mine = left.slice(*ids)
        left.except!(*ids)
        [item.product_family_id, mine]
      end
      return nil if left.any?
      return nil unless family_items.all? { |item| result[item.product_family_id].values.sum == item.quantity.to_i }

      result
    end

    # What the basket shows inside a bundle: the fixed products, then each
    # picked version.
    def bundle_items_shown(bundle, variant_picks)
      names = bundle.bundle_items.select(&:family_item?)
        .flat_map { |item| item.product_family.variants }.index_by(&:id)
      bundle.bundle_items.flat_map do |item|
        if item.family_item?
          variant_picks[item.product_family_id].map { |id, units| { "name" => names[id]&.name, "quantity" => units } }
        else
          [{ "name" => item.ingredient.name, "quantity" => item.quantity }]
        end
      end
    end

    # Whole quantities only (a distributor sells by the piece), and the same
    # product sent twice counts once.
    def merged_items
      @items.each_with_object(Hash.new(0)) do |raw, out|
        raw = raw.to_h.stringify_keys
        id = raw["listing_id"].to_s
        next if id.blank?

        qty = raw["quantity"].to_s
        out[id] += qty.match?(/\A\d+\z/) ? qty.to_i : -1
      end
    end
  end
end
