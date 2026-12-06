# frozen_string_literal: true

# The customers list shows each customer's last invoice date as a correlated
# MAX(invoice_date) over realized invoices. This partial index answers it with
# one backward index-only probe per customer, also when sorting by that column.
class AddRealizedCustomerInvoiceDateIndex < ActiveRecord::Migration[7.1]
  disable_ddl_transaction!

  def change
    add_index :customer_invoices, %i[customer_id invoice_date],
              where: "status IN ('confirmed', 'historical')",
              name: "index_customer_invoices_realized_on_customer_and_date",
              algorithm: :concurrently
  end
end
