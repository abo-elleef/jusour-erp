# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Expected time on the public menu", type: :request do
  let(:company) { create(:company) }
  let(:branch) { online_branch(company) }
  let(:item) { create(:menu_item, company: company, base_price_cents: 5_000) }
  let!(:area) { branch.delivery_areas.create!(company: company, name: "Dokki", delivery_minutes: 15) }
  let!(:untimed) { branch.delivery_areas.create!(company: company, name: "Giza") }
  let(:cashier) { create(:user, company: company, role: "cashier") }

  before do
    Current.company = company
    create(:location_menu_item, location: branch, menu_item: item, available: true)
    branch.update!(online_prep_min_minutes: 30, online_prep_max_minutes: 45)
  end

  def send_order(area: self.area)
    OnlineOrders::SubmitService.call(location: branch, params: online_params(item: item, area: area)).request
  end

  def status_page(request_record)
    get public_online_order_path(company_slug: company.slug, token: request_record.token, locale: "en")
    Nokogiri::HTML(response.body)
  end

  it "gives the checkout each area's time and the pickup time" do
    get public_menu_path(company_slug: company.slug, location_slug: branch.slug, locale: "en")

    doc = Nokogiri::HTML(response.body)
    options = JSON.parse(doc.at("[data-searchable-select-options]")["data-searchable-select-options"])
    expect(options.to_h { |o| [o["value"], o["expected"]] }).to eq(area.id => "45–60 minutes", untimed.id => nil)
    expect(doc.at("[data-online-order-target='expectedRow']")["data-pickup-text"]).to eq("30–45 minutes")
  end

  # An undeclared target throws in the browser and stops the total refreshing.
  it "declares every checkout element the page controller is given" do
    source = Rails.root.join("app/javascript/controllers/online_order_controller.js").read
    declared = source[/static targets = \[(.*?)\]/m, 1].scan(/"(\w+)"/).flatten

    get public_menu_path(company_slug: company.slug, location_slug: branch.slug, locale: "en")

    used = Nokogiri::HTML(response.body).css("[data-online-order-target]").flat_map { |el| el["data-online-order-target"].split }
    expect(used.uniq - declared).to be_empty
  end

  it "keeps the promised time on the order when the settings change later" do
    request_record = send_order
    branch.update!(online_prep_min_minutes: 60, online_prep_max_minutes: 90)

    expect(request_record.reload).to have_attributes(eta_min_minutes: 45, eta_max_minutes: 60)
    expect(status_page(request_record).at("[data-testid='expected-time']").text).to include("45–60 minutes")
  end

  it "shows clock times counted from the branch accepting the order" do
    request_record = send_order
    OnlineOrders::AcceptService.call(request: request_record, user: cashier)
    request_record.update_columns(decided_at: Time.zone.parse("2026-12-23 20:00"))

    expect(status_page(request_record).at("[data-testid='expected-time']").text).to include("8:45 PM", "9:00 PM")

    request_record.order.update_columns(delivered_at: Time.current)
    expect(status_page(request_record).at("[data-testid='expected-time']")).to be_nil
  end

  it "shows no time for an area without one" do
    expect(status_page(send_order(area: untimed)).at("[data-testid='expected-time']")).to be_nil
  end

  it "tells the customer when an accepted order was voided" do
    request_record = send_order
    OnlineOrders::AcceptService.call(request: request_record, user: cashier).order.update_columns(status: "cancelled")

    doc = status_page(request_record)
    expect(doc.at("#online-order-status")["data-status"]).to eq("cancelled")
    expect(doc.at("#online-order-status").text).to include("cancelled")
    expect(doc.at("[data-testid='expected-time']")).to be_nil
  end
end
