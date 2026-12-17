# frozen_string_literal: true

module Inventory
  class ConfirmStockTransferService
    class InsufficientStockError < StandardError; end

    # `shipment` is explicit: several may be open at once, so "the current one" is
    # ambiguous. Falls back to the only open shipment when not given.
    def initialize(transfer, user, line_quantities:, receipt_notes: nil, shipment: nil)
      @transfer = transfer
      @user = user
      @line_quantities = line_quantities.transform_keys(&:to_s)
      @receipt_notes = receipt_notes.presence
      @shipment = shipment || transfer.current_shipment
    end

    def call
      unless @shipment.present? && @shipment.in_transit? &&
             @shipment.stock_transfer_id == @transfer.id
        @transfer.errors.add(:status, I18n.t("inventory.stock_transfers.errors.cannot_confirm"))
        raise ActiveRecord::RecordInvalid, @transfer
      end

      ActiveRecord::Base.transaction do
        occurred_at = @transfer.occurred_at
        @shipment.stock_transfer_shipment_lines.each do |shipment_line|
          qty = received_quantity_for(shipment_line)
          shipment_line.update!(quantity_received: qty)
          transfer_line = shipment_line.stock_transfer_line
          transfer_line.update!(quantity_received: transfer_line.quantity_received.to_d + qty)
          move_stock!(transfer_line, qty, at: occurred_at) if qty.positive?
        end

        @shipment.update!(
          status: "received",
          received_at: occurred_at,
          received_by: @user,
          receipt_notes: @receipt_notes
        )

        @transfer.update!(
          status: @transfer.recalculated_status,
          received_at: occurred_at,
          received_by: @user
        )
      end

      @transfer
    end

    private

    # The receiver counts what physically arrived and is treated as the source of
    # truth — including when that is MORE than the sender recorded as dispatched.
    # Only a negative count is rejected.
    def received_quantity_for(shipment_line)
      line = shipment_line.stock_transfer_line
      raw = @line_quantities[line.id.to_s]
      return exact_quantity_for(shipment_line, raw) if @transfer.company.exact_stock_transfers?

      qty = raw.present? ? raw.to_d : shipment_line.quantity_sent.to_d
      raise ActiveRecord::RecordInvalid, shipment_line if qty.negative?

      qty
    end

    # Exact transfers: the receiver accepts the shipment as sent or voids it.
    def exact_quantity_for(shipment_line, raw)
      sent = shipment_line.quantity_sent.to_d
      return sent if raw.blank? || shipment_line.stock_transfer_line.same_quantity?(raw, sent)

      @transfer.errors.add(:base, I18n.t("inventory.stock_transfers.errors.exact_receive"))
      raise ActiveRecord::RecordInvalid, @transfer
    end

    # Each line leaves from its own source: a dedicated item is taken from its
    # kitchen even when the request names another.
    def move_stock!(line, quantity, at:)
      source = line.dedicated_source || @transfer.from_location
      cost_per_unit_cents = deduct_from_location!(line.ingredient, source, quantity, at: at)
      add_to_location!(line.ingredient, @transfer.to_location, quantity, cost_per_unit_cents, source: source, at: at)
    end

    def deduct_from_location!(ingredient, location, quantity, at:)
      draw = Inventory::BatchLedger.draw(Inventory::BatchLedger.batches_at(ingredient, location), quantity)
      remaining = quantity.to_d - draw.taken
      total_cost_cents = draw.cost_cents

      if remaining.positive?
        unless Setting.restrict_stock_transfers_to_source?
          total_cost_cents += remaining * ingredient.cost_per_unit_cents.to_d
          remaining = 0
        end
      end

      if remaining.positive?
        raise InsufficientStockError,
          I18n.t("inventory.stock_transfers.errors.insufficient_stock_at_send",
            ingredient: ingredient.name, quantity: quantity, available: quantity - remaining)
      end

      avg_cost = quantity.zero? ? ingredient.cost_per_unit_cents : Inventory::UnitCost.round(total_cost_cents / quantity)

      # Out at exactly the cost the destination batch is created at, so a
      # transfer moves value between locations without making or losing any.
      StockAdjustment.create!(
        ingredient: ingredient,
        user: @user,
        location: location,
        stock_transfer: @transfer,
        quantity_delta: -quantity,
        unit_cost_cents: avg_cost,
        adjustment_type: "transfer_out",
        reason_notes: transfer_note("out", location, @shipment.sequence, source: location),
        created_at: at,
        updated_at: at
      )

      avg_cost
    end

    def add_to_location!(ingredient, location, quantity, cost_per_unit_cents, source:, at:)
      ensure_ingredient_at_location!(ingredient, location)

      batch = Inventory::BatchLedger.add(
        ingredient: ingredient,
        location: location,
        quantity: quantity,
        cost_per_unit_cents: cost_per_unit_cents,
        received_on: @transfer.transferred_on,
        batch_reference: "XFER-#{@transfer.transfer_number}-#{@shipment.sequence}",
        created_at: at,
        updated_at: at
      )

      StockAdjustment.create!(
        ingredient: ingredient,
        user: @user,
        location: location,
        stock_batch: batch,
        stock_transfer: @transfer,
        quantity_delta: quantity,
        adjustment_type: "transfer_in",
        reason_notes: transfer_note("in", location, @shipment.sequence, source: source),
        created_at: at,
        updated_at: at
      )
    end

    def ensure_ingredient_at_location!(ingredient, location)
      location.ingredient_locations.find_or_create_by!(ingredient: ingredient) do |il|
        il.reorder_threshold = ingredient.reorder_threshold
        il.max_quantity = ingredient.max_quantity
        il.quantity_on_hand = 0
      end
    end

    def transfer_note(direction, location, sequence, source:)
      I18n.t("inventory.stock_transfers.adjustment.#{direction}",
        number: @transfer.transfer_number,
        shipment: sequence,
        from: source.name,
        to: @transfer.to_location.name,
        location: location.name)
    end
  end
end
