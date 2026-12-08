# frozen_string_literal: true

# Card payment of a storefront order through the company's Paymob account.
class AddCardPaymentToStorefrontOrderRequests < ActiveRecord::Migration[7.1]
  def change
    change_table :storefront_order_requests, bulk: true do |t|
      t.integer :payment_attempts, null: false, default: 0
      t.string :paymob_intention_id
      t.string :paymob_order_id
      t.string :paymob_transaction_id
      t.datetime :paid_at
      t.integer :paid_amount_cents
      t.jsonb :payment_events, null: false, default: []
      t.string :attention_reason
      t.text :attention_detail
    end
    add_index :storefront_order_requests, :paymob_transaction_id, unique: true
  end
end
