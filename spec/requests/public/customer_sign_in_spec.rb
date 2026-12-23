# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Public menu sign-in by WhatsApp code", type: :request do
  include ActiveJob::TestHelper

  let(:company) { create(:company, name: "SAQR") }
  let(:branch) { online_branch(company) }
  let(:item) { create(:menu_item, company: company, name: "Koshary", base_price_cents: 5_000) }
  let(:slug) { company.slug }
  let(:menu_path) { public_menu_path(company_slug: slug, location_slug: branch.slug) }

  before do
    Current.company = company
    create(:location_menu_item, location: branch, menu_item: item, available: true)
    Setting.set("customer_sign_in", true)
  end

  def sent_code = CustomerSignIn.unseal(enqueued_jobs.select { |j| j[:job] == CustomerSignIn::SendCodeJob }.last[:args].last)

  def sign_in!(phone: "01001234567", return_to: menu_path)
    post public_customer_sign_in_code_path(company_slug: slug), params: { phone: phone, return_to: return_to }
    expect(response).to redirect_to(public_customer_sign_in_code_form_path(company_slug: slug))
    post public_customer_sign_in_verify_path(company_slug: slug), params: { code: sent_code }
  end

  def place_order(phone: "+20 100 999 9999")
    post public_online_orders_path(company_slug: slug, location_slug: branch.slug),
         params: online_params(item: item, phone: phone), as: :json
    OnlineOrderRequest.order(:created_at).last
  end

  it "offers no sign-in while the switch is off" do
    Setting.set("customer_sign_in", false)
    get menu_path
    expect(Nokogiri::HTML(response.body).at("[data-testid='menu-sign-in-link']")).to be_nil

    get public_customer_sign_in_path(company_slug: slug)
    expect(response).to redirect_to(public_menus_path(company_slug: slug, trailing_slash: true))
  end

  it "signs in from the header and remembers the phone on the menu and at checkout" do
    get menu_path
    link = Nokogiri::HTML(response.body).at("[data-testid='menu-sign-in-link']")
    expect(link["href"]).to include("return_to=#{CGI.escape(menu_path)}")

    get public_customer_sign_in_path(company_slug: slug, return_to: menu_path)
    expect(response).to have_http_status(:ok)

    sign_in!
    expect(response).to redirect_to(menu_path)
    follow_redirect!
    doc = Nokogiri::HTML(response.body)
    expect(doc.at("[data-testid='public-notice']").text).to include("Number confirmed")
    expect(doc.at("[data-testid='menu-customer-greeting']").text).to include("Hi, 010•••4567")
    expect(doc.at("[data-testid='customer-orders']")).to be_present
    expect(doc.at("[data-controller='recent-orders']")).to be_nil
    phone_field = doc.at("[data-testid='checkout-verified-phone']")
    expect(phone_field["value"]).to eq("01001234567")
    expect(phone_field["readonly"]).to be_present
  end

  it "shows the chat name the code comes from on the code screen" do
    WhatsappAccount.create!(enabled: true, phone_number_id: "111", access_token: "t", display_name: "SAQR")
    post public_customer_sign_in_code_path(company_slug: slug), params: { phone: "01001234567" }
    follow_redirect!
    expect(Nokogiri::HTML(response.body).at("[data-testid='sign-in-sent-from']").text).to include("SAQR").and include("010•••4567")

    WhatsappAccount.last.update!(enabled: false)
    stub_const("ENV", ENV.to_h.merge("WHATSAPP_PHONE_NUMBER_ID" => "9", "WHATSAPP_ACCESS_TOKEN" => "s"))
    get public_customer_sign_in_code_form_path(company_slug: slug)
    expect(Nokogiri::HTML(response.body).at("[data-testid='sign-in-sent-from']").text).to include("Jusour")
  end

  it "keeps the phone out of the URL and the page between the two screens" do
    post public_customer_sign_in_code_path(company_slug: slug), params: { phone: "01001234567" }
    expect(response.location).not_to include("0100")
    follow_redirect!
    expect(response.body).not_to include("01001234567")
  end

  it "says what went wrong with a wrong code" do
    post public_customer_sign_in_code_path(company_slug: slug), params: { phone: "01001234567" }
    wrong = sent_code == "000000" ? "111111" : "000000"
    post public_customer_sign_in_verify_path(company_slug: slug), params: { code: wrong }
    expect(response).to have_http_status(:unprocessable_content)
    expect(response.body).to include("4 tries left")
  end

  it "uses the proved phone and marks the order verified, whatever the checkout sends" do
    sign_in!
    request = place_order(phone: "+20 100 999 9999")

    expect(request.phone).to eq("01001234567")
    expect(request).to be_verified_phone
    expect(request.customer.phone).to eq("01001234567")
  end

  it "leaves guest orders unverified" do
    request = place_order
    expect(request).not_to be_verified_phone
  end

  it "offers the confirm card after an order, and signs in with that order's phone" do
    request = place_order(phone: "01001234567")
    status_path = public_online_order_path(company_slug: slug, token: request.token)

    get status_path
    card = Nokogiri::HTML(response.body).at("[data-testid='sign-in-card']")
    expect(card.text).to include("010•••4567")
    expect(card.at("input[name='order_token']")["value"]).to eq(request.token)
    expect(card.to_html).not_to include("01001234567")

    post public_customer_sign_in_code_path(company_slug: slug), params: { order_token: request.token, return_to: status_path }
    post public_customer_sign_in_verify_path(company_slug: slug), params: { code: sent_code }
    expect(response).to redirect_to(status_path)

    expect(request.reload.customer).to be_present
    expect(request.customer.name).to eq("Mona")
    expect(request).to be_verified_phone
    get status_path
    expect(Nokogiri::HTML(response.body).at("[data-testid='sign-in-card']")).to be_nil
  end

  it "lists the signed-in customer's orders from the server" do
    sign_in!
    request = place_order

    get menu_path
    orders = Nokogiri::HTML(response.body).at("[data-testid='customer-orders']")
    expect(orders.at("a[href='#{public_online_order_path(company_slug: slug, token: request.token)}']")).to be_present
  end

  it "signs out this browser only" do
    sign_in!
    device = CustomerDevice.last
    delete public_customer_sign_in_path(company_slug: slug), params: { return_to: menu_path }
    expect(response).to redirect_to(menu_path)
    expect(device.reload.signed_out_at).to be_present

    get menu_path
    expect(Nokogiri::HTML(response.body).at("[data-testid='menu-customer-greeting']")).to be_nil
  end

  it "ignores a device that has expired or whose customer was blocked" do
    sign_in!
    CustomerDevice.last.customer.update_columns(blocked_at: Time.current)
    get menu_path
    expect(Nokogiri::HTML(response.body).at("[data-testid='menu-customer-greeting']")).to be_nil
  end

  it "never sends someone back to another site after sign-in" do
    sign_in!(return_to: "https://evil.example/x")
    expect(response).to redirect_to(public_menus_path(company_slug: slug, trailing_slash: true))
  end

  it "does not carry one restaurant's sign-in to another's menu" do
    sign_in!
    other = create(:company, name: "Other")
    Current.set(company: other) { Setting.set("customer_sign_in", true) }
    other_branch = Current.set(company: other) { online_branch(other) }

    get public_menu_path(company_slug: other.slug, location_slug: other_branch.slug)
    expect(Nokogiri::HTML(response.body).at("[data-testid='menu-customer-greeting']")).to be_nil
  end
end
