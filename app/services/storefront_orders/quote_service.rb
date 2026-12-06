# frozen_string_literal: true

module StorefrontOrders
  # Prices a storefront basket on the server. The browser only sends listing ids
  # and quantities; every price comes from the product (Ingredient#selling_price_cents,
  # the same list price a rep's invoice line starts from), per the product's own
  # unit. A product without a price can't be bought online.
  class QuoteService
    MAX_LINES = 50
    MAX_QUANTITY = 9_999

    Result = Struct.new(:lines, :errors, :subtotal_cents, :delivery_fee_cents, keyword_init: true) do
      def ok? = errors.empty? && lines.any?
      def total_cents = subtotal_cents + delivery_fee_cents

      # What the request keeps: the prices in force when the customer sent it.
      def snapshot
        { "lines" => lines, "subtotal_cents" => subtotal_cents,
          "delivery_fee_cents" => delivery_fee_cents, "total_cents" => total_cents }
      end
    end

    def self.call(...) = new(...).call

    # items: [{ "listing_id" =>, "quantity" => }]
    def initialize(storefront:, items:, delivery_fee_cents: 0)
      @storefront = storefront
      @items = Array(items).first(MAX_LINES)
      @delivery_fee_cents = delivery_fee_cents.to_i
    end

    def call
      errors = []
      wanted = merged_items
      listings = StorefrontListing.visible.includes(:ingredient).where(id: wanted.keys).index_by(&:id)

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

      Result.new(lines: lines, errors: errors, subtotal_cents: lines.sum { |l| l["line_total_cents"] },
                 delivery_fee_cents: lines.any? ? @delivery_fee_cents : 0)
    end

    private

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
