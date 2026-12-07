# frozen_string_literal: true

class AddDeliveryAddressToCustomerInvoices < ActiveRecord::Migration[7.1]
  def change
    add_column :customer_invoices, :delivery_address, :text
  end
end
