# frozen_string_literal: true

# An invoice paid partly from the customer's credit and the rest by its payment
# method: whether to use the credit, and how much of it the invoice took.
class AddCreditSplitToCustomerInvoices < ActiveRecord::Migration[7.1]
  def change
    add_column :customer_invoices, :use_customer_credit, :boolean, default: false, null: false
    add_column :customer_invoices, :customer_credit_cents, :bigint, default: 0, null: false
  end
end
