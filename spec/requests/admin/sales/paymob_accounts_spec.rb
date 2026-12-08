# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Admin::Sales Paymob account", type: :request do
  include Devise::Test::IntegrationHelpers
  include_context "storefront orders setup"

  it "lets the owner save the keys, encrypted, and creates the card method" do
    sign_in owner
    get edit_admin_sales_paymob_account_path
    expect(response).to have_http_status(:ok)

    patch admin_sales_paymob_account_path, params: { payment_gateway_account: {
      enabled: "1", mode: "test", card_integration_id: "123", secret_key: "egy_sk_test_x", public_key: "egy_pk_test_x",
      api_key: "k", hmac_secret: "h", treasury_id: ""
    } }

    expect(response).to redirect_to(edit_admin_sales_paymob_account_path)
    account = PaymentGatewayAccount.paymob
    expect(account).to be_ready
    raw = ActiveRecord::Base.connection.select_value("SELECT secret_key FROM payment_gateway_accounts WHERE id = '#{account.id}'")
    expect(raw).not_to include("egy_sk_test_x")
    get edit_admin_sales_paymob_account_path
    expect(response.body).not_to include("egy_sk_test_x")
  end

  it "keeps everyone but the owner out" do
    sign_in web_rep
    get edit_admin_sales_paymob_account_path
    expect(response).to have_http_status(:redirect)
    expect(response).not_to redirect_to(edit_admin_sales_paymob_account_path)
  end
end
