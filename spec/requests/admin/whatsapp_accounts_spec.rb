# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Admin WhatsApp settings and customer sign-in", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { create(:company, name: "SAQR") }
  let(:owner) { create(:user, :owner, company: company) }

  before { Current.company = company }

  # A request clears Current, so read the switch for this company explicitly.
  def sign_in_on? = Current.set(company: company) { Setting.customer_sign_in? }

  it "is linked from Settings for the owner of a restaurant" do
    sign_in owner
    get admin_settings_path
    link = Nokogiri::HTML(response.body).at("[data-testid='settings-whatsapp'] a")
    expect(link["href"]).to eq(edit_admin_whatsapp_account_path)
  end

  it "is for the owner only" do
    sign_in create(:user, :manager, company: company)
    get edit_admin_whatsapp_account_path
    expect(response).to redirect_to(admin_settings_path)
  end

  it "saves the account, keeps the token encrypted, and keeps it when left blank" do
    sign_in owner
    patch admin_whatsapp_account_path, params: { whatsapp_account: {
      enabled: "1", display_name: "SAQR", phone_number_id: "123456", business_account_id: "789",
      access_token: "secret-token", auth_template_name: "customer_login_code"
    } }
    expect(response).to redirect_to(edit_admin_whatsapp_account_path)
    account = WhatsappAccount.last
    expect(account.access_token).to eq("secret-token")

    patch admin_whatsapp_account_path, params: { whatsapp_account: { display_name: "SAQR Fried Chicken", access_token: "" } }
    expect(account.reload.access_token).to eq("secret-token")
    expect(account.display_name).to eq("SAQR Fried Chicken")

    get edit_admin_whatsapp_account_path
    expect(response.body).not_to include("secret-token")
    expect(Nokogiri::HTML(response.body).at("[data-testid='whatsapp-status']").text).to include("SAQR Fried Chicken")
  end

  it "refuses to turn sign-in on with no sender" do
    sign_in owner
    allow(Rails.env).to receive(:local?).and_return(false)
    patch customer_sign_in_admin_whatsapp_account_path, params: { customer_sign_in: "1" }
    expect(flash[:alert]).to be_present
    expect(sign_in_on?).to be(false)
  end

  it "turns sign-in on when a sender is ready, and counts this month's codes" do
    sign_in owner
    WhatsappAccount.create!(enabled: true, phone_number_id: "1", access_token: "t")
    allow(Rails.env).to receive(:local?).and_return(false)
    patch customer_sign_in_admin_whatsapp_account_path, params: { customer_sign_in: "1" }
    expect(sign_in_on?).to be(true)

    CustomerPhoneCode.create!(company: company, phone: "01001234567", code_digest: "x", expires_at: 1.minute.from_now, sender: "own")
    get edit_admin_whatsapp_account_path
    expect(Nokogiri::HTML(response.body).at("[data-testid='whatsapp-codes-this-month']").text).to include(I18n.t("whatsapp_accounts.codes_this_month", own: 1, shared: 0, locale: :ar))
  end

  it "sends a test code through the account and records the result" do
    sign_in owner
    account = WhatsappAccount.create!(enabled: false, phone_number_id: "1", access_token: "t")
    client = instance_double(Whatsapp::CloudApi)
    allow(Whatsapp::CloudApi).to receive(:new).and_return(client)
    expect(client).to receive(:send_auth_code).with(hash_including(phone: "01001234567")).and_return("wamid.1")

    post test_admin_whatsapp_account_path, params: { phone: "٠١٠٠١٢٣٤٥٦٧" }
    expect(flash[:notice]).to be_present
    expect(account.reload.last_test_at).to be_present

    allow(client).to receive(:send_auth_code).and_raise(Whatsapp::Error, "131026 Message undeliverable")
    post test_admin_whatsapp_account_path, params: { phone: "01001234567" }
    expect(account.reload.last_test_error).to include("131026")
  end

  it "signs a customer out of one remembered phone" do
    sign_in owner
    customer = create(:customer, phone: "01001234567", phone_verified_at: Time.current)
    device, = CustomerDevice.start!(customer: customer, phone: "01001234567", user_agent: "iPhone")

    get admin_customer_path(customer, tab: "overview"), headers: { "Turbo-Frame" => Admin::CustomersController::TAB_FRAME }
    contact = Nokogiri::HTML(response.body).at("[data-testid='customer-phone-verified']")
    expect(contact.text).not_to include("<span")
    delete admin_customer_device_path(customer, device)
    expect(response).to redirect_to(admin_customer_path(customer))
    expect(device.reload.signed_out_at).to be_present
  end
end
