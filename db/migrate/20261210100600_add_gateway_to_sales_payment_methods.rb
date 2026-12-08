# frozen_string_literal: true

# A payment method settled by an online gateway ("paymob"): the card method a
# website customer pays with. It is not offered on the rep's invoice form.
class AddGatewayToSalesPaymentMethods < ActiveRecord::Migration[7.1]
  def change
    add_column :sales_payment_methods, :gateway, :string
  end
end
