# frozen_string_literal: true

module Inventory
  # For a company with one-step transfers (Company#direct_stock_transfers): a
  # requested transfer is sent in full and received in full right away, by the
  # same user, through the same send and receive services the two-step flow
  # uses. So the stock movement, batches, costs and shipment record are exactly
  # what a send followed by a full receipt would have written.
  #
  # All or nothing: if the send or the receipt fails (for example, not enough
  # stock at the source), nothing moves and the transfer stays requested.
  class CompleteStockTransferDirectlyService
    def initialize(transfer, user)
      @transfer = transfer
      @user = user
    end

    def call
      ActiveRecord::Base.transaction do
        SendStockTransferService.new(@transfer, @user, line_quantities: {}).call
        shipment = @transfer.stock_transfer_shipments.in_transit.order(:sequence).last
        ConfirmStockTransferService.new(@transfer, @user, line_quantities: {}, shipment: shipment).call
      end

      @transfer
    end
  end
end
