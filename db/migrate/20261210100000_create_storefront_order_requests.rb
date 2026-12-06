# frozen_string_literal: true

# A visitor's basket sent from the public storefront. It waits for sales to
# review it and turn it into a normal draft CustomerInvoice (or reject it), so
# spam and abandoned baskets never use up invoice numbers or touch stock.
class CreateStorefrontOrderRequests < ActiveRecord::Migration[7.1]
  def change
    create_table :storefront_order_requests, id: :uuid do |t|
      t.references :company, type: :uuid, null: false, foreign_key: true
      t.references :storefront, type: :uuid, null: false, foreign_key: true
      t.references :location, type: :uuid, null: false, foreign_key: true
      t.references :customer, type: :uuid, foreign_key: true
      t.references :delivery_area, type: :uuid, foreign_key: true
      t.references :shipping_company, type: :uuid, foreign_key: true
      t.references :sales_payment_method, type: :uuid, foreign_key: true
      t.references :customer_invoice, type: :uuid, foreign_key: true, index: { unique: true }
      t.references :decided_by, type: :uuid, foreign_key: { to_table: :users }

      t.string :status, null: false, default: "pending_review"
      t.string :fulfillment, null: false
      t.string :payment_choice, null: false
      t.string :customer_name, null: false
      t.string :phone, null: false
      t.string :email
      t.string :address
      t.string :note
      t.jsonb :cart, null: false, default: []
      t.jsonb :quote, null: false, default: {}
      t.integer :subtotal_cents, null: false, default: 0
      t.integer :delivery_fee_cents, null: false, default: 0
      t.integer :total_cents, null: false, default: 0
      t.string :token, null: false
      t.string :reject_reason
      t.string :reject_note
      t.datetime :decided_at
      t.string :ip
      t.string :user_agent
      t.timestamps
    end

    add_index :storefront_order_requests, :token, unique: true
    add_index :storefront_order_requests, %i[company_id status created_at]
    add_index :storefront_order_requests, %i[company_id phone]
    add_index :storefront_order_requests, %i[ip created_at]
  end
end
