# frozen_string_literal: true

# card_refunds: Paymob transaction id => what was given back, when and by whom.
# refund_started_at: set while a refund's outcome isn't known yet.
class AddCardRefundsToStorefrontOrderRequests < ActiveRecord::Migration[7.1]
  def change
    add_column :storefront_order_requests, :card_refunds, :jsonb, null: false, default: {}
    add_column :storefront_order_requests, :refund_started_at, :datetime
  end
end
