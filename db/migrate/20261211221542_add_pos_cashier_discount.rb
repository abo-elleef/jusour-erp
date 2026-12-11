# frozen_string_literal: true

# A cashier can take a discount (a percentage or an amount) off a POS order.
# Up to the company's limit it goes straight on; above it the branch's discount
# PIN is needed. The order_discounts row keeps who gave it, how, and why.
class AddPosCashierDiscount < ActiveRecord::Migration[7.1]
  def change
    add_column :company_settings, :pos_discount_max_percent, :decimal, precision: 5, scale: 2, null: false, default: 0

    add_column :locations, :discount_pin_digest, :string
    add_column :locations, :discount_pin_failed_attempts, :integer, null: false, default: 0
    add_column :locations, :discount_pin_locked_until, :datetime

    add_column :order_discounts, :discount_type, :string
    add_column :order_discounts, :percent, :decimal, precision: 5, scale: 2
    # For an amount discount: what the cashier typed. amount_cents is what the
    # order gets now (never more than its items cost, nor above the limit without the PIN).
    add_column :order_discounts, :requested_amount_cents, :integer
    add_column :order_discounts, :reason, :text
    add_reference :order_discounts, :applied_by, type: :uuid, foreign_key: { to_table: :users }
    add_column :order_discounts, :pin_approved, :boolean, null: false, default: false
  end
end
