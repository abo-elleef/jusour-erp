# frozen_string_literal: true

# A company's own account at an online payment gateway (Paymob for now). Each
# company signs its own merchant contract; the money goes to them, never to
# Jusour. The keys are stored encrypted (ActiveRecord::Encryption).
class CreatePaymentGatewayAccounts < ActiveRecord::Migration[7.1]
  def change
    create_table :payment_gateway_accounts, id: :uuid do |t|
      t.references :company, type: :uuid, null: false, foreign_key: true
      t.references :sales_payment_method, type: :uuid, foreign_key: true
      t.string :provider, null: false, default: "paymob"
      t.string :mode, null: false, default: "test"
      t.boolean :enabled, null: false, default: false
      t.text :secret_key
      t.text :public_key
      t.text :api_key
      t.text :hmac_secret
      t.string :card_integration_id
      t.datetime :last_checked_at
      t.string :last_check_error
      t.timestamps
    end
    add_index :payment_gateway_accounts, %i[company_id provider], unique: true
  end
end
