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
  class BackfillAdjustmentSources
    UUID = /[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/
    # Order numbers restart every day at each branch. A day of slack for the
    # midnight edge between the movement's clock time and the business day.
    ORDER_DAY_MARGIN = 1

    Result = Data.define(:linked, :unmatched, :examples)

    def self.call(...) = new(...).call

    def initialize(apply: false)
      @apply = apply
      @linked = Hash.new(0)
      @unmatched = Hash.new(0)
      @examples = Hash.new { |h, k| h[k] = [] }
      @cache = {}
    end

    def call
      scope = StockAdjustment.unscoped.where(source_id: nil)
        .where(adjustment_type: %w[consumption customer_sale customer_return production_consumption
          production_output cycle_count_correction consolidation_out consolidation_in clear_all_stock])
        .joins("JOIN ingredients ON ingredients.id = stock_adjustments.ingredient_id")
        .select("stock_adjustments.*, ingredients.company_id AS ingredient_company_id")

      scope.find_each do |adjustment|
        source = find_source(adjustment)
        if source
          @linked[adjustment.adjustment_type] += 1
          adjustment.update_columns(source_type: source.class.base_class.name, source_id: source.id) if @apply
        else
          @unmatched[adjustment.adjustment_type] += 1
          @examples[adjustment.adjustment_type] << adjustment.reason_notes if @examples[adjustment.adjustment_type].size < 3
        end
      end

      Result.new(linked: @linked, unmatched: @unmatched, examples: @examples)
    end

    private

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
      day = adjustment.created_at.in_time_zone("Africa/Cairo").to_date
      key = [:order, company_id, adjustment.location_id, number, day]
      return @cache[key] if @cache.key?(key)

      candidates = Order.unscoped.where(company_id: company_id, location_id: adjustment.location_id, order_number: number)
      @cache[key] = candidates.where(business_date: ..(day + ORDER_DAY_MARGIN)).order(business_date: :desc).first ||
        candidates.find_by(business_date: nil)
    end

    def cached(model, company_id, **conditions)
      key = [model.name, company_id, conditions]
      return @cache[key] if @cache.key?(key)

      @cache[key] = model.unscoped.find_by(company_id: company_id, **conditions)
    end
  end
end
