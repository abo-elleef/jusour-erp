# frozen_string_literal: true

module Inventory
  class VendorInvoiceStockHandler
    # Fire a price-change alert when a received price moves more than ±5% from
    # the ingredient's most recent recorded price (across any vendor).
    PRICE_CHANGE_THRESHOLD = 0.05

    def initialize(invoice, user)
      @invoice = invoice
      @user = user
    end

    def receive_line(line)
      location = @invoice.location
      # A service line (delivery, a tax line…) is billed, not received: no
      # batch, no balance, no average, no price alert. It still remembers the
      # vendor, so the item is offered first on that vendor's next invoice.
      return link_supplier_to_ingredient(line) if line.ingredient.service?

      # Convert the entered purchase unit (e.g. gallons) to the base stock unit.
      qty = line.base_quantity
      return if qty <= 0

      ensure_ingredient_at_location!(line.ingredient, location)
      Inventory::RunningAverageCost.record!(ingredient: line.ingredient, quantity: qty,
                                            value_cents: qty * line.base_unit_price_cents.to_d)

      batch = Inventory::BatchLedger.add(
        ingredient: line.ingredient,
        location: location,
        quantity: qty,
        supplier: @invoice.supplier,
        vendor_invoice_line: line,
        cost_per_unit_cents: line.base_unit_price_cents,
        received_on: @invoice.received_on,
        expires_on: line.expires_on,
        batch_reference: line.batch_reference
      )

      StockAdjustment.create!(
        ingredient: line.ingredient,
        user: @user,
        location: location,
        stock_batch: batch,
        quantity_delta: qty,
        adjustment_type: "vendor_invoice",
        source: @invoice,
        reason_notes: "Received via vendor invoice #{@invoice.invoice_number} at #{location.name}"
      )

      record_price_history(line)
      link_supplier_to_ingredient(line)
    end

    def reverse_line(line)
      # An invoice edit reverses every line then re-receives it, so the row this
      # line recorded has to go — otherwise the stale price stays next to the
      # corrected one and the trend page shows a swing that never happened.
      # Voiding an invoice deliberately leaves stock in place, so it leaves the
      # price history alone too: price history mirrors stock.
      SupplierPriceHistory.where(vendor_invoice_line_id: line.id).delete_all

      batch = line.stock_batch
      return unless batch

      # Received while the item was still goods; converting it to a service
      # wrote that balance off already. Taking the quantity out again would
      # leave a service holding negative stock, so only free the batch.
      return batch.update!(vendor_invoice_line_id: nil) if line.ingredient.service?

      qty = line.base_quantity
      # The batch may already be partially (or fully) drawn down by production,
      # sales, or other consumption. Reversing still removes the full received
      # quantity from the balance (which may go negative), but the batches give
      # up only what they hold: this line's batch first, then the location's
      # others oldest-first. A batch never goes below zero.
      location = batch.location || @invoice.location
      # Takes back what the receipt added to the running average, at the price
      # the batch carries now (landed cost included). The edit re-receives at
      # the new price.
      Inventory::RunningAverageCost.record!(ingredient: line.ingredient, quantity: -qty,
                                            value_cents: -qty * batch.cost_per_unit_cents.to_d)

      StockAdjustment.create!(
        ingredient: line.ingredient,
        user: @user,
        location: location,
        stock_batch: batch,
        quantity_delta: -qty,
        adjustment_type: "vendor_invoice",
        source: @invoice,
        reason_notes: "Reversed vendor invoice #{@invoice.invoice_number} edit"
      )

      from_batch = [[batch.quantity_remaining.to_d, 0].max, qty].min
      # Unlink the batch from this line so receive_line can attach a fresh one.
      batch.update!(quantity_remaining: batch.quantity_remaining.to_d - from_batch,
                    vendor_invoice_line_id: nil)
      rest = qty - from_batch
      return unless rest.positive?

      Inventory::BatchLedger.draw(Inventory::BatchLedger.batches_at(line.ingredient, location), rest)
    end

    private

    def ensure_ingredient_at_location!(ingredient, location)
      location.ingredient_locations.find_or_create_by!(ingredient: ingredient) do |il|
        il.reorder_threshold = ingredient.reorder_threshold
        il.max_quantity = ingredient.max_quantity
        il.quantity_on_hand = 0
      end
    end

    # A received line is proof this vendor actually supplies this ingredient, so
    # the supplier's catalogue learns it here instead of waiting for someone to
    # type the link by hand. An existing link is left exactly as it is: its
    # price, vendor product name and preferred flag are maintained on the
    # ingredient page, and a receipt is no reason to overwrite that.
    def link_supplier_to_ingredient(line)
      # The first vendor to deliver an ingredient becomes its preferred source.
      # Once any link exists the choice belongs to whoever set it, so later
      # vendors link without touching it.
      first_supplier = line.ingredient.supplier_ingredients.none?

      SupplierIngredient.find_or_create_by!(
        supplier_id: @invoice.supplier_id,
        ingredient_id: line.ingredient_id
      ) do |link|
        link.price_cents = line.base_unit_price_cents
        link.preferred = first_supplier
      end
    end

    def record_price_history(line)
      # Track the per-base-unit price so it stays consistent with stock costing.
      price = line.base_unit_price_cents

      # Baseline for the price-change alert: the ingredient's most recent price
      # across ALL vendors, captured before we insert this invoice's row.
      ingredient_last_price = SupplierPriceHistory
        .where(ingredient: line.ingredient)
        .most_recent_first
        .first&.price_cents

      # Same ordering as the baseline above: two receipts can land on one
      # effective_date, and the price that stands is the one recorded last.
      last_price = SupplierPriceHistory
        .where(supplier: @invoice.supplier, ingredient: line.ingredient)
        .most_recent_first
        .first&.price_cents

      # Per-vendor dedup: only store a new row when this supplier's price changed.
      if last_price != price
        SupplierPriceHistory.create!(
          supplier: @invoice.supplier,
          ingredient: line.ingredient,
          price_cents: price,
          effective_date: @invoice.invoice_date,
          recorded_by_user: @user,
          vendor_invoice_line: line
        )
      end

      notify_significant_price_change(line, ingredient_last_price, price)
    end

    def notify_significant_price_change(line, baseline_cents, new_cents)
      return if baseline_cents.nil? || baseline_cents.zero?

      change_ratio = (new_cents - baseline_cents).abs / baseline_cents.to_d
      return if change_ratio <= PRICE_CHANGE_THRESHOLD

      Inventory::NotifyPriceChangeJob.perform_later(
        line.ingredient_id, @invoice.supplier_id, baseline_cents, new_cents, @invoice.id
      )
    end
  end
end
