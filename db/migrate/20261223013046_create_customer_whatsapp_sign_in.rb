# frozen_string_literal: true

# Public-menu customers prove their phone with a WhatsApp code and the browser
# is remembered (docs/plans/whatsapp-customer-sign-in.md).
#
# whatsapp_accounts: a company's own WhatsApp Cloud API sender (its Meta account,
# billed to its own card), like payment_gateway_accounts for Paymob.
# customer_phone_codes: every code sent; the counts are the spam limits and the
# monthly cost figure.
# customer_devices: one remembered browser; the cookie holds the raw token, only
# its digest is stored here, with the phone it proved.
class CreateCustomerWhatsappSignIn < ActiveRecord::Migration[7.1]
  def change
    create_table :whatsapp_accounts, id: :uuid do |t|
      t.uuid :company_id, null: false
      t.boolean :enabled, default: false, null: false
      t.string :phone_number_id
      t.string :business_account_id
      t.text :access_token
      t.string :auth_template_name, default: "customer_login_code", null: false
      t.string :display_name
      t.datetime :last_test_at
      t.string :last_test_error
      t.timestamps
    end
    add_index :whatsapp_accounts, :company_id, unique: true

    create_table :customer_phone_codes, id: :uuid do |t|
      t.uuid :company_id, null: false
      t.string :phone, null: false
      t.string :code_digest, null: false
      t.datetime :expires_at, null: false
      t.integer :attempts, default: 0, null: false
      t.datetime :consumed_at
      t.string :sender, null: false
      t.string :locale
      t.string :ip
      t.string :user_agent
      t.string :whatsapp_message_id
      t.datetime :sent_at
      t.string :send_error
      t.timestamps
    end
    add_index :customer_phone_codes, %i[company_id phone created_at]
    add_index :customer_phone_codes, %i[company_id created_at]
    add_index :customer_phone_codes, %i[ip created_at]

    create_table :customer_devices, id: :uuid do |t|
      t.uuid :company_id, null: false
      t.uuid :customer_id, null: false
      t.string :phone, null: false
      t.string :token_digest, null: false
      t.string :user_agent
      t.datetime :last_seen_at, null: false
      t.datetime :expires_at, null: false
      t.datetime :signed_out_at
      t.timestamps
    end
    add_index :customer_devices, :token_digest, unique: true
    add_index :customer_devices, %i[company_id customer_id]
    add_foreign_key :customer_devices, :customers

    add_column :customers, :phone_verified_at, :datetime
    add_column :company_settings, :customer_sign_in, :boolean, default: false, null: false
    add_column :online_order_requests, :verified_phone, :boolean, default: false, null: false
  end
end
