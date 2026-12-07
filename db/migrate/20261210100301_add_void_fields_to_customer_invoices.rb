# frozen_string_literal: true

# Who cancelled an invoice, when and why. Needed once a confirmed invoice
# (stock and money already posted) can be cancelled, not just a draft.
class AddVoidFieldsToCustomerInvoices < ActiveRecord::Migration[7.1]
  def change
    add_column :customer_invoices, :voided_at, :datetime
    add_reference :customer_invoices, :voided_by, type: :uuid, foreign_key: { to_table: :users }
    add_column :customer_invoices, :void_reason, :text
  end
end
