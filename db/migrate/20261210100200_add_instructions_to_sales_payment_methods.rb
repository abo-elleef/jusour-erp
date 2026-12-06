# frozen_string_literal: true

# What a storefront visitor reads before paying by this method: the InstaPay
# address or wallet number to send to, and anything else they need.
class AddInstructionsToSalesPaymentMethods < ActiveRecord::Migration[7.1]
  def change
    add_column :sales_payment_methods, :instructions, :string, limit: 500
  end
end
