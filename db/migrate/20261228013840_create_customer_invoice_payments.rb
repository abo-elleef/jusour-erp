# frozen_string_literal: true

# The payments of a customer invoice paid by more than one method: one row each.
class CreateCustomerInvoicePayments < ActiveRecord::Migration[7.1]
  def change
    create_table :customer_invoice_payments, id: :uuid do |t|
      t.references :company, null: false, type: :uuid, foreign_key: true
      t.references :customer_invoice, null: false, type: :uuid, foreign_key: true
      t.references :sales_payment_method, type: :uuid, foreign_key: true
      t.references :voucher, type: :uuid, foreign_key: true, index: { unique: true }
      # Who took or approved it, and whose drawer counts it when it is cash.
      t.references :received_by, type: :uuid, foreign_key: { to_table: :users }
      t.references :rejected_by, type: :uuid, foreign_key: { to_table: :users }
      t.string :payment_method, null: false
      t.string :status, null: false, default: "draft"
      t.bigint :amount_cents, null: false
      t.datetime :received_at
      t.datetime :rejected_at
      t.timestamps
    end
    add_check_constraint :customer_invoice_payments, "amount_cents > 0", name: "customer_invoice_payments_amount_positive"
    add_index :customer_invoice_payments, %i[company_id status]
  end
end
