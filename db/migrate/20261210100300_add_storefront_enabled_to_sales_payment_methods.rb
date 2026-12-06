# frozen_string_literal: true

# Which named methods a storefront visitor may pick. Off by default: a card
# machine at the counter or an internal bank method must not appear online.
class AddStorefrontEnabledToSalesPaymentMethods < ActiveRecord::Migration[7.1]
  def change
    add_column :sales_payment_methods, :storefront_enabled, :boolean, null: false, default: false
  end
end
