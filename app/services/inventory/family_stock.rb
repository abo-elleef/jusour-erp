# frozen_string_literal: true

module Inventory
  # A product family's stock for purchasing: each variant's on-hand at each
  # stock location, its reorder level there, what it sold over the last
  # +days+ days (net of returns), and a suggested order quantity.
  #
  # Suggested order, per location: when on-hand is at or below the reorder
  # level, enough to bring it back up to the location's max quantity. With no
  # max set, enough to reach twice the reorder level. Nothing when no reorder
  # level is set: there is no rule to suggest from.
  class FamilyStock
    Cell = Struct.new(:on_hand, :reorder_threshold, :max_quantity, :suggested, keyword_init: true) do
      def low? = reorder_threshold.to_d.positive? && on_hand.to_d <= reorder_threshold.to_d
    end
    Row = Struct.new(:variant, :cells, :sold, keyword_init: true) do
      def on_hand = cells.values.sum { |c| c.on_hand.to_d }
      def suggested = cells.values.sum { |c| c.suggested.to_d }
      def low? = cells.values.any?(&:low?)
    end

    DEFAULT_DAYS = 90

    attr_reader :locations, :rows, :days

    def initialize(family, days: DEFAULT_DAYS)
      @family = family
      @days = days
    end

    def call
      variants = @family.variants.where(active: true).stocked
        .includes(:unit_ref, :ingredient_locations, ingredient_option_values: :product_option_value)
        .order(:name).to_a
      @locations = (Location.active.central_kitchens.ordered.to_a + Location.active.branches.ordered.to_a)
        .select { |loc| variants.any? { |v| v.can_access_location?(loc) } }
      sold = sold_by_variant(variants.map(&:id))

      @rows = variants.map do |variant|
        by_location = variant.ingredient_locations.index_by(&:location_id)
        cells = @locations.to_h do |location|
          next [location.id, nil] unless variant.can_access_location?(location)

          stock = by_location[location.id]
          [location.id, cell(stock)]
        end.compact
        Row.new(variant: variant, cells: cells, sold: sold[variant.id].to_d)
      end
      self
    end

    def totals_by_location
      @locations.to_h do |location|
        [location.id, @rows.sum { |r| r.cells[location.id]&.on_hand.to_d }]
      end
    end

    private

    def cell(stock)
      on_hand = stock&.quantity_on_hand.to_d
      threshold = stock&.reorder_threshold.to_d
      max = stock&.max_quantity.to_d
      Cell.new(on_hand: on_hand, reorder_threshold: threshold, max_quantity: max,
               suggested: suggestion(on_hand, threshold, max))
    end

    def suggestion(on_hand, threshold, max)
      return 0 unless threshold.positive? && on_hand <= threshold

      target = max.positive? ? max : threshold * 2
      [target - on_hand, 0].max
    end

    # Units sold on realized invoices minus units back on realized credit
    # notes, over the window.
    def sold_by_variant(ids)
      from = @days.days.ago.to_date
      sold = CustomerInvoiceLine.joins(:customer_invoice)
        .merge(CustomerInvoice.realized.where(invoice_date: from..))
        .where(ingredient_id: ids).group(:ingredient_id).sum(:quantity)
      back = CreditNoteLine.joins(:credit_note)
        .merge(CreditNote.realized.where(credit_note_date: from..))
        .where(ingredient_id: ids).group(:ingredient_id).sum(:quantity)
      ids.to_h { |id| [id, sold[id].to_d - back[id].to_d] }
    end
  end
end
