# frozen_string_literal: true

# An invoice-level discount on customer invoices (percentage or fixed amount),
# taken off the goods, never the delivery fee. discount_cents is the resolved
# amount; each line keeps its share in discount_share_cents so per-product
# reports and returns use the price actually paid.
class AddDiscountToCustomerInvoices < ActiveRecord::Migration[7.1]
  def change
    change_table :customer_invoices, bulk: true do |t|
      t.string :discount_type
      t.decimal :discount_percent, precision: 5, scale: 2
      t.bigint :discount_amount_cents, default: 0, null: false
      t.bigint :discount_cents, default: 0, null: false
      t.text :discount_notes
    end
    add_column :customer_invoice_lines, :discount_share_cents, :bigint, default: 0, null: false
  end
end
