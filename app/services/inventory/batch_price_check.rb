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
  # in the kitchen, say) is compared with its usual batch price instead: the
  # median of its priced batches with stock, across every branch.
  #
  # Problems, worst first:
  #   void_invoice   the batch came in on an invoice that is now void or draft
  #   line_mismatch  the batch's price is more than 1% from its invoice line's,
  #                  e.g. the line was edited or its unit changed after
  #                  receiving. Only the price: a received quantity left on an
  #                  old conversion is history, and the average uses what is
  #                  left, which later counts have set.
  #   zero_price     priced at 0, so it would pull the average down for free
  #   far_off        FAR_FACTOR times above or below the reference, the size of
  #                  a unit mix-up (a carton priced as a piece)
  # Each problem batch gets a fix price, or none when the invoice must change:
  #   - differs from its invoice line: the line's own price. This is the batch
  #     left on an old unit conversion after the line was recalculated. Not
  #     when the line's price is itself far off the reference: then the line
  #     is what is wrong.
  #   - zero or far off, not from an invoice (stock take, transfer, ...): the
  #     reference price, when that comes from an invoice.
  #   - zero, not from an invoice, ingredient never invoiced: the usual batch
  #     price. Only zero: a far-off batch might be the right one and the rest
  #     wrong, and with no invoice there is nothing to tell them apart.
  #   - zero, and no other batch has a price either: the ingredient's typed
  #     cost, when there is one. The last resort, so labelled as such.
  #   - zero or far off, from an invoice line it still matches: none. The
  #     batch only repeats its invoice line, so the line is what is wrong.
  #   - on a void or draft invoice: none.
  class BatchPriceCheck
    FAR_FACTOR = 3
    LINE_TOLERANCE = BigDecimal("0.01")
    KINDS = %w[void_invoice line_mismatch zero_price far_off].freeze
    # What an invoice line's base price needs (Ingredient#to_base: the main
    # unit and every alternate unit), preloaded so the page stays a few
    # queries however many batches it lists.
    UNIT_PRELOAD = [:unit_ref, { ingredient_units: :unit_ref }].freeze

    # fix_source: "invoice_line" (its own line's price) or "last_invoice".
    Problem = Struct.new(:batch, :kinds, :fix_cents, :fix_source, keyword_init: true) do
      def fixable? = !fix_cents.nil?

      # What the fix does to the stock value of this batch.
      def change_cents = fixable? ? batch.quantity_remaining.to_d * (fix_cents - batch.cost_per_unit_cents.to_d) : 0
    end

    Row = Struct.new(:ingredient, :reference_cents, :reference_invoice, :on_hand, :shelf_value_cents,
                     :problems, keyword_init: true) do
      def shelf_average_cents = on_hand.positive? ? (shelf_value_cents / on_hand) : nil
      def fixable_problems = problems.select(&:fixable?)
      def change_cents = fixable_problems.sum(&:change_cents)

      # The starting average once the fixable batches take their fix price.
      def fixed_average_cents
        return shelf_average_cents if fixable_problems.empty? || on_hand.zero?

        (shelf_value_cents + change_cents) / on_hand
      end

      # How far the bad batches move the stock's value: the sort key, so the
      # mistakes that matter most come first.
      def impact_cents
        problems.sum do |p|
          target = p.fix_cents || reference_cents
          target ? p.batch.quantity_remaining.to_d * (p.batch.cost_per_unit_cents.to_d - target).abs : 0
        end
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

    # Gives every fixable problem batch of +ingredient+ (or only +batch_ids+)
    # its fix price. Returns the batches changed. The change is audited on the
    # batch (who, when, from, to).
    def self.fix!(ingredient:, batch_ids: nil)
      row = new.row_for(ingredient)
      return [] if row.nil?

      problems = row.fixable_problems
      problems = problems.select { |p| batch_ids.map(&:to_s).include?(p.batch.id.to_s) } if batch_ids
      StockBatch.transaction do
        problems.map do |p|
          p.batch.update!(cost_per_unit_cents: p.fix_cents)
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
    # Active ingredients only: an inactive one is no longer bought or used.
    def batches_scope
      scope = StockBatch.joins(:ingredient).with_stock.where(ingredients: { active: true })
        .includes(:location, ingredient: UNIT_PRELOAD,
                  vendor_invoice_line: [:vendor_invoice, :unit_ref, { ingredient: UNIT_PRELOAD }])
      scope = scope.where(location_id: @location_id) if @location_id
      scope
    end

    def build(scope)
      by_ingredient = scope.to_a.group_by(&:ingredient)
      return [] if by_ingredient.empty?

      invoice_prices = IngredientLastInvoiceCost.batch_call(by_ingredient.keys)
      usual_prices = usual_prices_for(by_ingredient.keys.reject { |ing| invoice_prices[ing] })

      by_ingredient.filter_map do |ingredient, batches|
        invoice = invoice_prices[ingredient]
        reference = invoice ? invoice.unit_cost_cents.to_d : usual_prices[ingredient.id]
        problems = batches.filter_map do |batch|
          kinds = kinds_for(batch, reference)
          next if kinds.empty?

          fix_cents, fix_source = fix_for(batch, kinds, reference, invoice)
          Problem.new(batch: batch, kinds: kinds, fix_cents: fix_cents, fix_source: fix_source)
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
        kinds << "line_mismatch" if apart?(batch.cost_per_unit_cents, line.base_unit_price_cents)
      end
      price = batch.cost_per_unit_cents.to_d
      if price.zero?
        kinds << "zero_price"
      elsif far?(price, reference)
        kinds << "far_off"
      end
      kinds
    end

    # [cents, source] or [nil, nil]; see the class comment for the rules.
    def fix_for(batch, kinds, reference, last_invoice)
      return [nil, nil] if kinds.include?("void_invoice")

      line = batch.vendor_invoice_line
      if kinds.include?("line_mismatch")
        line_price = line.base_unit_price_cents.to_d
        return [nil, nil] if !line_price.positive? || far?(line_price, reference)

        return [line_price, "invoice_line"]
      end
      return [nil, nil] if line # matches its line: the line is what is wrong
      return [reference, "last_invoice"] if last_invoice
      return [nil, nil] unless kinds == %w[zero_price]
      return [reference, "usual_batch"] if reference&.positive?

      typed = batch.ingredient.cost_per_unit_cents.to_d
      typed.positive? ? [typed, "typed_cost"] : [nil, nil]
    end

    # { ingredient_id => median priced batch cost }, over every branch so the
    # price a fix takes does not depend on the branch filter.
    def usual_prices_for(ingredients)
      return {} if ingredients.empty?

      StockBatch.with_stock.where(ingredient_id: ingredients.map(&:id)).where("cost_per_unit_cents > 0")
        .pluck(:ingredient_id, :cost_per_unit_cents)
        .group_by(&:first)
        .transform_values { |pairs| median(pairs.map { |_, cents| cents.to_d }) }
    end

    def far?(price, reference)
      return false unless reference&.positive? && price.positive?

      ratio = price / reference
      ratio >= FAR_FACTOR || ratio <= BigDecimal(1) / FAR_FACTOR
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
