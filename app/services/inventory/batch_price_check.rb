# frozen_string_literal: true

module Inventory
  # Step 1 of moving ingredient cost to a running weighted average: find the
  # stock batches whose unit price is wrong before their prices become the
  # starting average.
  #
  # The switch-over starts each ingredient's average from the stock on hand
  # (value of the batches still holding stock ÷ their quantity), so only those
  # batches are checked. A used-up batch can no longer move the average.
  #
  # Each batch is compared with the ingredient's reference price: what the
  # last confirmed, non-void invoice paid per base unit
  # (IngredientLastInvoiceCost). An ingredient never bought on an invoice (made
  # in the kitchen, say) is compared with the median of its own batches
  # instead, and gets no one-click fix: there is no invoice to trust.
  #
  # Problems, worst first:
  #   void_invoice   the batch came in on an invoice that is now void or draft
  #   line_mismatch  the batch no longer agrees with its invoice line (quantity
  #                  or price more than 1% apart), e.g. the line was edited or
  #                  its unit changed after receiving
  #   zero_price     priced at 0, so it would pull the average down for free
  #   far_off        FAR_FACTOR times above or below the reference, the size of
  #                  a unit mix-up (a carton priced as a piece)
  # The first two are fixed on the invoice, which is the source; the last two
  # can take the reference price here (#fix!).
  class BatchPriceCheck
    FAR_FACTOR = 3
    LINE_TOLERANCE = BigDecimal("0.01")
    KINDS = %w[void_invoice line_mismatch zero_price far_off].freeze
    FIXABLE = %w[zero_price far_off].freeze

    Problem = Struct.new(:batch, :kinds, keyword_init: true) do
      def fixable? = kinds.all? { |k| FIXABLE.include?(k) }
    end

    Row = Struct.new(:ingredient, :reference_cents, :reference_invoice, :on_hand, :shelf_value_cents,
                     :problems, keyword_init: true) do
      def shelf_average_cents = on_hand.positive? ? (shelf_value_cents / on_hand) : nil
      def fixable_problems = reference_invoice ? problems.select(&:fixable?) : []

      # The starting average once the fixable batches take the reference price.
      def fixed_average_cents
        return shelf_average_cents if fixable_problems.empty? || on_hand.zero?

        delta = fixable_problems.sum do |p|
          p.batch.quantity_remaining.to_d * (reference_cents - p.batch.cost_per_unit_cents.to_d)
        end
        (shelf_value_cents + delta) / on_hand
      end

      # How far the bad batches move the stock's value: the sort key, so the
      # mistakes that matter most come first.
      def impact_cents
        return 0 unless reference_cents

        problems.sum { |p| p.batch.quantity_remaining.to_d * (p.batch.cost_per_unit_cents.to_d - reference_cents).abs }
      end
    end

    def initialize(location_id: nil, kind: nil)
      @location_id = location_id
      @kind = kind
    end

    # The kind asked for, or nil when no batch here has it (a branch without
    # that problem shows everything rather than an empty list).
    def kind
      @kind if counts.key?(@kind)
    end

    # Ingredients with at least one problem batch, biggest impact first.
    def rows
      @rows ||= build_rows
    end

    # { kind => number of batches } over every problem, before the kind filter.
    def counts
      @counts ||= all_rows.flat_map(&:problems).flat_map(&:kinds).tally
    end

    # Sets every fixable problem batch of +ingredient+ (or only +batch_ids+) to
    # the ingredient's reference price. Returns the batches changed. The
    # change is audited on the batch (who, when, from, to).
    def self.fix!(ingredient:, batch_ids: nil)
      row = new.row_for(ingredient)
      return [] if row.nil? || row.reference_invoice.nil?

      problems = row.fixable_problems
      problems = problems.select { |p| batch_ids.map(&:to_s).include?(p.batch.id.to_s) } if batch_ids
      StockBatch.transaction do
        problems.map do |p|
          p.batch.update!(cost_per_unit_cents: row.reference_cents)
          p.batch
        end
      end
    end

    def row_for(ingredient)
      build(batches_scope.where(ingredient_id: ingredient.id)).first
    end

    private

    def build_rows
      rows = all_rows
      rows = rows.filter_map { |row| narrow(row) } if kind
      rows.sort_by { |row| [-row.impact_cents, row.ingredient.name.to_s] }
    end

    def all_rows
      @all_rows ||= build(batches_scope)
    end

    def narrow(row)
      problems = row.problems.select { |p| p.kinds.include?(@kind) }
      return nil if problems.empty?

      row.dup.tap { |r| r.problems = problems }
    end

    # Through the ingredient, so the company scope applies: batches carry none.
    def batches_scope
      scope = StockBatch.joins(:ingredient).with_stock
        .includes(:location, :ingredient, vendor_invoice_line: :vendor_invoice)
      scope = scope.where(location_id: @location_id) if @location_id
      scope
    end

    def build(scope)
      by_ingredient = scope.to_a.group_by(&:ingredient)
      return [] if by_ingredient.empty?

      invoice_prices = IngredientLastInvoiceCost.batch_call(by_ingredient.keys)

      by_ingredient.filter_map do |ingredient, batches|
        invoice = invoice_prices[ingredient]
        reference = invoice ? invoice.unit_cost_cents.to_d : median(batches.map { |b| b.cost_per_unit_cents.to_d }.select(&:positive?))
        problems = batches.filter_map do |batch|
          kinds = kinds_for(batch, reference)
          Problem.new(batch: batch, kinds: kinds) if kinds.any?
        end
        next if problems.empty?

        Row.new(ingredient: ingredient, reference_cents: reference, reference_invoice: invoice&.invoice,
                on_hand: batches.sum { |b| b.quantity_remaining.to_d },
                shelf_value_cents: batches.sum { |b| b.quantity_remaining.to_d * b.cost_per_unit_cents.to_d },
                problems: problems.sort_by { |p| [KINDS.index(p.kinds.first), p.batch.received_on] })
      end
    end

    def kinds_for(batch, reference)
      kinds = []
      line = batch.vendor_invoice_line
      if line
        invoice = line.vendor_invoice
        kinds << "void_invoice" if invoice.draft || invoice.payment_status == "void"
        kinds << "line_mismatch" if apart?(batch.quantity_received, line.base_quantity) ||
                                    apart?(batch.cost_per_unit_cents, line.base_unit_price_cents)
      end
      price = batch.cost_per_unit_cents.to_d
      if price.zero?
        kinds << "zero_price"
      elsif reference&.positive?
        ratio = price / reference
        kinds << "far_off" if ratio >= FAR_FACTOR || ratio <= BigDecimal(1) / FAR_FACTOR
      end
      kinds
    end

    def apart?(a, b)
      a = a.to_d
      b = b.to_d
      biggest = [a.abs, b.abs].max
      biggest.positive? && (a - b).abs / biggest > LINE_TOLERANCE
    end

    def median(values)
      return nil if values.empty?

      sorted = values.sort
      mid = sorted.size / 2
      sorted.size.odd? ? sorted[mid] : (sorted[mid - 1] + sorted[mid]) / 2
    end
  end
end
