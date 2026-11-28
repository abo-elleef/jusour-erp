# frozen_string_literal: true

module Inventory
  # Fills stock_adjustments.source on movements booked before the column
  # existed, by reading the document out of the reason text each service wrote:
  #
  #   "Auto-deducted from Order 357"            → that branch's order 357 of that day
  #   "Voided Order 42 (2026-11-14) — …"       → order 42 of 2026-11-14 at that branch
  #   "Sold via invoice SI-2026-00006"          → the sales invoice
  #   "Returned via credit note CN-2026-00001"  → the customer credit note
  #   "… run 5abe087f-…" / "تراجع MFG-2026-…"   → the production run
  #   "Stock take #7d6761d2-…"                  → the stock take
  #   "Consolidated into X (CODE)"              → the other ingredient
  #   clear-all-stock rows                      → their location
  #
  # Runs that were deleted since stay unlinked.
  #
  # Only rows with no source yet; a reason that matches no record is left alone
  # and counted. Dry run unless apply: true.
  #
  # relink_orders: true instead re-reads the draw-downs linked to an order
  # created after the movement itself: an earlier run of this backfill let the
  # match reach the next business day's order with the same number (numbers
  # restart daily). Each gets the right order, or no link when none matches,
  # since the one it has is certainly wrong.
  class BackfillAdjustmentSources
    UUID = /[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/
    # Order numbers restart every day at each branch. A day of slack for the
    # midnight edge between the movement's clock time and the business day.
    ORDER_DAY_MARGIN = 1

    SOURCE_TYPES = %w[consumption customer_sale customer_return production_consumption production_output
                      cycle_count_correction consolidation_out consolidation_in clear_all_stock].freeze

    Result = Data.define(:linked, :unmatched, :examples)

    def self.call(...) = new(...).call

    def initialize(apply: false, relink_orders: false)
      @apply = apply
      @relink_orders = relink_orders
      @linked = Hash.new(0)
      @unmatched = Hash.new(0)
      @examples = Hash.new { |h, k| h[k] = [] }
      @cache = {}
    end

    def call
      scope.find_each do |adjustment|
        source = find_source(adjustment)
        if source
          @linked[adjustment.adjustment_type] += 1
          adjustment.update_columns(source_type: source.class.base_class.name, source_id: source.id) if @apply
        else
          @unmatched[adjustment.adjustment_type] += 1
          @examples[adjustment.adjustment_type] << adjustment.reason_notes if @examples[adjustment.adjustment_type].size < 3
          adjustment.update_columns(source_type: nil, source_id: nil) if @apply && @relink_orders
        end
      end

      Result.new(linked: @linked, unmatched: @unmatched, examples: @examples)
    end

    private

    def scope
      base = StockAdjustment.unscoped
        .joins("JOIN ingredients ON ingredients.id = stock_adjustments.ingredient_id")
        .select("stock_adjustments.*, ingredients.company_id AS ingredient_company_id")
      return base.where(source_id: nil).where(adjustment_type: SOURCE_TYPES) unless @relink_orders

      base.where(adjustment_type: "consumption", source_type: "Order")
        .joins("JOIN orders linked ON linked.id = stock_adjustments.source_id")
        .where("linked.created_at > stock_adjustments.created_at")
    end

    def find_source(adjustment)
      notes = adjustment.reason_notes.to_s
      company_id = adjustment[:ingredient_company_id]

      case adjustment.adjustment_type
      when "consumption" then order_for(adjustment, notes, company_id)
      when "customer_sale"
        number = notes[/Sold via invoice (\S+)/, 1]
        number && cached(CustomerInvoice, company_id, invoice_number: number)
      when "customer_return"
        number = notes[/Returned via credit note (\S+)/, 1]
        number && cached(CreditNote, company_id, credit_note_number: number)
      when "production_consumption", "production_output"
        if (id = notes[/(?:run|تشغيل) (#{UUID})/o, 1])
          cached(ManufacturingRun, company_id, id: id)
        elsif (number = notes[/MFG-\d{4}-\d+/])
          cached(ManufacturingRun, company_id, run_number: number)
        end
      when "cycle_count_correction"
        if (id = notes[/Stock take #(#{UUID})/o, 1])
          cached(StockTake, company_id, id: id)
        elsif notes.start_with?("تصفير كل المخزون", "Clear all stock") && adjustment.location_id
          # Older "clear all stock" runs were booked as count corrections.
          cached(Location, company_id, id: adjustment.location_id)
        end
      when "consolidation_out", "consolidation_in"
        code = notes[/\(([^()]+)\)\s*\z/, 1]
        code && cached(Ingredient, company_id, code: code)
      when "clear_all_stock"
        adjustment.location_id && cached(Location, company_id, id: adjustment.location_id)
      end
    end

    def order_for(adjustment, notes, company_id)
      if (m = notes.match(/Voided Order (\S+) \((\d{4}-\d{2}-\d{2})\)/))
        return cached(Order, company_id, order_number: m[1], location_id: adjustment.location_id, business_date: m[2])
      end

      number = notes[/Auto-deducted from Order (\S+)/, 1]
      return unless number

      # Stock leaves when the order completes, on or after its business day —
      # sometimes months later for an old order closed late — so the match is
      # the latest order with that number at that branch up to the movement.
      # It must already exist when the movement was written: without that, the
      # day of slack picked the next business day's order with the same number.
      day = adjustment.created_at.in_time_zone("Africa/Cairo").to_date
      key = [:order, company_id, adjustment.location_id, number, adjustment.created_at]
      return @cache[key] if @cache.key?(key)

      candidates = Order.unscoped.where(company_id: company_id, location_id: adjustment.location_id, order_number: number)
        .where(created_at: ..adjustment.created_at)
      @cache[key] = candidates.where(business_date: ..(day + ORDER_DAY_MARGIN))
        .order(business_date: :desc, created_at: :desc).first || candidates.find_by(business_date: nil)
    end

    def cached(model, company_id, **conditions)
      key = [model.name, company_id, conditions]
      return @cache[key] if @cache.key?(key)

      @cache[key] = model.unscoped.find_by(company_id: company_id, **conditions)
    end
  end
end
