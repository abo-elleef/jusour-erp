# frozen_string_literal: true

# Phase 2 of customer capture: a QR on the printed receipt lets the guest link
# the order to their phone themselves (ReceiptsController#claim).
class AddReceiptClaimToLocationsAndOrders < ActiveRecord::Migration[7.1]
  def change
    add_column :locations, :receipt_claim_qr, :boolean, null: false, default: false
    add_column :orders, :customer_claimed_at, :datetime
  end
end
