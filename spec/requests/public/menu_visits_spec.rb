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
    expect(root["data-action"]).to eq("online-order:step->menu-visit#step")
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
