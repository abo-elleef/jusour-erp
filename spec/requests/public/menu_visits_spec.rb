# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Public menu visits", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { create(:company) }
  let(:branch) { online_branch(company) }
  let(:item) { create(:menu_item, company: company, name: "Koshary", base_price_cents: 5_000) }
  let(:place) { { company_slug: company.slug, location_slug: branch.slug } }
  let(:headers) { { "User-Agent" => "Mozilla/5.0 (iPhone)" } }

  before do
    Current.company = company
    create(:location_menu_item, location: branch, menu_item: item, available: true)
  end

  def seen(step, **extra)
    post public_menu_seen_path(place), params: { step: step, **extra }, headers: headers, as: :json
  end

  def send_order(**overrides)
    post public_online_orders_path(place), params: { order: online_params(item: item, **overrides).to_json }, headers: headers
  end

  it "wires the tracker into the menu" do
    get public_menu_path(place)
    root = Nokogiri::HTML(response.body).at("[data-controller~='menu-visit']")
    expect(root["data-menu-visit-url-value"]).to eq(public_menu_seen_path(place))
    expect(root["data-action"]).to eq("online-order:step->menu-visit#step online-order:checkout->menu-visit#checkout")
    expect(root["data-menu-visit-checkout-url-value"]).to eq(public_menu_checkout_seen_path(place))
    expect(MenuVisit.count).to eq(0)
  end

  it "follows one browser from the menu to the order, with the source it came from" do
    seen("menu", tag: "qr")
    seen("basket")
    expect(response).to have_http_status(:no_content)
    send_order
    expect(response).to have_http_status(:created)

    visit = MenuVisit.sole
    expect(visit).to have_attributes(source: "qr", furthest_step: 4, company_id: company.id, location_id: branch.id)
    expect(OnlineOrderRequest.sole.menu_visit).to eq(visit)
  end

  it "knows a visit opened from the saved app" do
    seen("menu", tag: "app")
    expect(MenuVisit.sole.source).to eq("app")
  end

  it "counts an order whose page never reported, and not a refused one" do
    send_order(phone: "12")
    expect(MenuVisit.count).to eq(0)
    send_order
    expect(OnlineOrderRequest.sole.menu_visit.furthest_step).to eq(4)
  end

  describe "the same browser sending the same basket again" do
    let(:area) { branch.delivery_areas.create!(company: company, name: "Dokki", fee_cents: 1_500) }

    it "opens the waiting order instead of making another" do
      send_order(area: area)
      first = response.parsed_body["url"]
      send_order(area: area)

      expect(response).to have_http_status(:created)
      expect(response.parsed_body["url"]).to eq(first)
      expect(OnlineOrderRequest.count).to eq(1)
    end

    it "takes a different basket, address or note as a new order" do
      send_order(area: area)
      send_order(area: area, address: "9 Tahrir St")
      expect(OnlineOrderRequest.count).to eq(2)

      OnlineOrderRequest.where(address: "9 Tahrir St").delete_all
      send_order(area: area, note: "No onions")
      expect(OnlineOrderRequest.count).to eq(2)

      OnlineOrderRequest.where(note: "No onions").delete_all
      send_order(area: area, items: [{ "menu_item_id" => item.id, "quantity" => 3 }])
      expect(OnlineOrderRequest.count).to eq(2)
    end

    it "takes the same basket again once the first is decided" do
      send_order
      Current.company = company # the request cleared it
      OnlineOrders::AcceptService.call(request: OnlineOrderRequest.sole, user: create(:user, company: company, role: "cashier"))
      send_order
      expect(OnlineOrderRequest.count).to eq(2)
    end

    it "does not show one browser's order to another" do
      send_order
      first = response.parsed_body["url"]
      reset!
      send_order
      expect(response.parsed_body["url"]).not_to eq(first)
    end

    it "keeps a second pay-first order, whose screenshot may be the right one" do
      branch.online_payment_methods.create!(payment_method: "instapay", enabled: true, requires_proof: true, pay_to: "saqr@instapay")
      2.times do
        post public_online_orders_path(place), headers: headers,
             params: { order: online_params(item: item, payment_method: "instapay").to_json,
                       payment_proof_image: fixture_file_upload("storefront_product.png", "image/png") }
      end
      expect(OnlineOrderRequest.count).to eq(2)
    end
  end

  def checkout(**details)
    post public_menu_checkout_seen_path(place), params: details, headers: headers, as: :json
  end

  it "notes where the checkout stopped, by names and codes only" do
    seen("checkout")
    checkout(fulfillment: "delivery", field: "phone")
    checkout(field: "01001234567", refusal: "blocked")
    expect(MenuVisit.sole).to have_attributes(fulfillment: "delivery", last_field: "phone", last_refusal: nil, refusals: {})

    2.times { checkout(refusal: "missing_proof") }
    expect(MenuVisit.sole).to have_attributes(last_refusal: "missing_proof", refusals: { "missing_proof" => 2 })
  end

  it "drops the refusal as the reason, but not its count, once pickup or delivery changes" do
    seen("checkout")
    checkout(fulfillment: "delivery", refusal: "missing_proof")
    checkout(fulfillment: "delivery", field: "address")
    expect(MenuVisit.sole.last_refusal).to eq("missing_proof")
    checkout(fulfillment: "pickup")
    expect(MenuVisit.sole).to have_attributes(last_refusal: nil, refusals: { "missing_proof" => 1 })
  end

  it "keeps a missing choice in the item popup out of the checkout's reason" do
    seen("item")
    checkout(refusal: "missing_choice")
    expect(MenuVisit.sole).to have_attributes(last_refusal: nil, refusals: { "missing_choice" => 1 })
  end

  it "counts the server's refusals on the visit, also when the order is sent after" do
    seen("checkout")
    send_order(phone: "12")
    expect(response).to have_http_status(:unprocessable_content)
    send_order
    expect(response).to have_http_status(:created)
    expect(MenuVisit.sole).to have_attributes(furthest_step: 4, refusals: { "invalid_phone" => 1 })
  end

  it "still answers a refused order when noting it fails" do
    seen("checkout")
    allow(MenuVisits::CheckoutRecorder).to receive(:call).and_raise(ActiveRecord::StatementInvalid)
    send_order(phone: "12")
    expect(response.parsed_body["error"]).to eq("invalid_phone")
  end

  it "never starts a visit from the checkout, and does not count staff" do
    checkout(field: "phone")
    expect(MenuVisit.count).to eq(0)
    seen("checkout")
    sign_in create(:user, :owner, company: company)
    checkout(field: "phone")
    expect(MenuVisit.sole.last_field).to be_nil
  end

  it "knows every refusal the order service can answer with, named in both languages" do
    codes = Rails.root.join("app/services/online_orders/submit_service.rb").read.scan(/fail\(:(\w+)/).flatten
    codes += %w[prepay_required too_large]
    expect(codes.uniq - MenuVisit::REFUSALS).to be_empty
    %i[ar en].each do |locale|
      MenuVisit::REFUSALS.each { |code| expect(I18n.exists?("accounting.menu_funnels.refusal_codes.#{code}", locale)).to be(true), code }
      MenuVisit::CHECKOUT_FIELDS.each { |field| expect(I18n.exists?("accounting.menu_funnels.fields.#{field}", locale)).to be(true), field }
    end
  end

  it "names only fields the checkout has" do
    create(:delivery_area, location: branch) if FactoryBot.factories.registered?(:delivery_area)
    get public_menu_path(place)
    names = Nokogiri::HTML(response.body).css("[data-online-order-target=checkoutForm] [name]").map { |input| input["name"] }.uniq
    expect(names - ["website"]).to all(be_in(MenuVisit::CHECKOUT_FIELDS))
  end

  it "still takes the order when counting fails" do
    allow(MenuVisits::Recorder).to receive(:call).and_raise(ActiveRecord::StatementInvalid)
    send_order
    expect(response).to have_http_status(:created)
    expect(OnlineOrderRequest.sole.menu_visit).to be_nil
  end

  it "does not let the browser claim an order" do
    seen("sent")
    expect(response).to have_http_status(:unprocessable_content)
    expect(MenuVisit.count).to eq(0)
  end

  it "does not count signed-in staff" do
    sign_in create(:user, :owner, company: company)
    seen("menu")
    expect(MenuVisit.count).to eq(0)
  end

  it "keeps the source tag when a single branch opens directly" do
    branch
    get public_menus_path(company_slug: company.slug, src: "qr")
    expect(response).to redirect_to(public_menu_path(place.merge(src: "qr")))
  end
end
