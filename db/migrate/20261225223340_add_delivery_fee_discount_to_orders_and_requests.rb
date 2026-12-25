# frozen_string_literal: true

# What an area's offer took off the delivery fee. delivery_fee_cents stays what
# the customer is charged, so existing rows (0 off) keep their meaning.
class AddDeliveryFeeDiscountToOrdersAndRequests < ActiveRecord::Migration[7.1]
  def change
    %i[orders online_order_requests storefront_order_requests].each do |table|
      add_column table, :delivery_fee_discount_cents, :integer, null: false, default: 0
    end
  end
end
