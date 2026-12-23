# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Following an online order", type: :request do
  include ActiveSupport::Testing::TimeHelpers

  let(:company) { create(:company) }
  let(:branch) { online_branch(company) }
  let(:item) { create(:menu_item, company: company, base_price_cents: 5_000) }
  let(:area) { branch.delivery_areas.create!(company: company, name: "Dokki", delivery_minutes: 15) }
  let(:cashier) { create(:user, company: company, role: "cashier") }

  before do
    Current.company = company
    create(:location_menu_item, location: branch, menu_item: item, available: true)
    branch.update!(online_prep_min_minutes: 30, online_prep_max_minutes: 45, online_tracking_enabled: true)
  end

  def send_order(area: self.area, accept: true)
    request_record = OnlineOrders::SubmitService.call(location: branch, params: online_params(item: item, area: area)).request
    OnlineOrders::AcceptService.call(request: request_record, user: cashier) if accept
    request_record.reload
  end

  def page(request_record, locale: "en")
    get public_online_order_path(company_slug: company.slug, token: request_record.token, locale: locale)
    expect(response).to have_http_status(:ok)
    Nokogiri::HTML(response.body)
  end

  def step(doc) = doc.at("#online-order-status")["data-step"]
  def live?(doc) = doc.at("[data-controller~='order-tracking']").present?

  def version(request_record)
    get public_online_order_path(company_slug: company.slug, token: request_record.token, format: :json)
    expect(response.headers["Cache-Control"]).to include("no-store")
    response.parsed_body.fetch("version")
  end

  it "follows a delivery order through the steps the cashier marks" do
    request_record = send_order(accept: false)
    versions = [version(request_record)]
    doc = page(request_record)
    expect([step(doc), live?(doc)]).to eq(["confirming", true])
    expect(doc.at("[data-order-tracking-version-value]")["data-order-tracking-version-value"]).to eq(versions.last)

    Current.company = company # a request clears it
    OnlineOrders::AcceptService.call(request: request_record, user: cashier)
    versions << version(request_record)
    doc = page(request_record)
    expect([step(doc), live?(doc)]).to eq(["preparing", true])
    expect(doc.at("[data-testid='expected-time']")).to be_present

    order = request_record.reload.order
    order.mark_delivery_stage!("picked_up", by: cashier)
    versions << version(request_record)
    doc = page(request_record)
    expect([step(doc), live?(doc)]).to eq(["on_the_way", true])
    expect(doc.at("[aria-current='step']").text).to include("On the way")
    expect(doc.at("#online-order-status").text).to include("Order ##{order.order_number}")
    expect(doc.at("#online-order-status").text).not_to include("Confirmed")

    order.reload.mark_delivery_stage!("delivered", by: cashier)
    versions << version(request_record)
    doc = page(request_record)
    expect([step(doc), live?(doc)]).to eq(["delivered", false])
    expect(doc.at("[data-testid='expected-time']")).to be_nil
    expect(versions.uniq.size).to eq(4)
  end

  it "tells a pickup customer when the kitchen marks the order ready" do
    request_record = send_order(area: nil)
    expect(step(page(request_record))).to eq("preparing")

    request_record.order.start_prep!
    request_record.order.mark_ready!

    doc = page(request_record)
    expect(step(doc)).to eq("ready")
    expect(doc.css("[data-testid='order-steps'] li").size).to eq(3)
    expect(doc.at("[data-testid='expected-time']")).to be_nil
  end

  it "says the order is late after the promised time, with the branch's contact" do
    request_record = send_order
    before = version(request_record)
    travel_to(request_record.decided_at + 61.minutes) do
      expect(version(request_record)).not_to eq(before)
      doc = page(request_record)
      expect(step(doc)).to eq("preparing")
      expect(doc.at("[data-testid='running-late']")).to be_present
      expect(doc.at("[data-testid='expected-time']")).to be_nil
      expect(doc.at("#online-order-status").text).to include("WhatsApp")
    end
  end

  it "never calls an order late once it was completed or delivered" do
    completed = send_order
    completed.order.update_columns(status: "completed")
    delivered = send_order
    delivered.order.update_columns(delivered_at: Time.current)

    travel_to(completed.decided_at + 61.minutes) do
      expect(page(completed).at("[data-testid='running-late']")).to be_nil
      expect(page(delivered).at("[data-testid='running-late']")).to be_nil
    end
  end

  it "never calls an order late when no time was promised" do
    branch.update!(online_prep_min_minutes: nil, online_prep_max_minutes: nil)
    request_record = send_order

    travel_to(request_record.decided_at + 2.hours) do
      doc = page(request_record)
      expect(step(doc)).to eq("preparing")
      expect(doc.at("[data-testid='running-late']")).to be_nil
    end
  end

  it "stops following an order nobody finished marking" do
    request_record = send_order

    travel_to(request_record.decided_at + 5.hours) do
      doc = page(request_record)
      expect(doc.at("#online-order-status").text).to include("Confirmed")
      expect([step(doc).presence, live?(doc), doc.at(".order-scene")]).to eq([nil, false, nil])
    end
  end

  it "shows no steps for a voided order" do
    request_record = send_order
    before = version(request_record)
    request_record.order.update_columns(status: "cancelled")

    expect(version(request_record)).not_to eq(before)
    doc = page(request_record)
    expect([step(doc).presence, live?(doc), doc.at("[data-testid='order-steps']")]).to eq([nil, false, nil])
  end

  it "has every step in Arabic" do
    request_record = send_order
    { "preparing" => {}, "on_the_way" => { picked_up_at: Time.current }, "delivered" => { delivered_at: Time.current } }.each do |name, marks|
      request_record.order.update_columns(marks) if marks.any?
      doc = page(request_record, locale: "ar")
      expect(step(doc)).to eq(name)
      expect(doc.to_html).not_to match(/translation[ _]missing/i)
    end
  end

  it "is off for a new branch" do
    expect(create(:location, company: company).online_tracking_enabled).to be(false)
  end

  context "when the branch has not switched it on" do
    before { branch.update!(online_tracking_enabled: false) }

    it "keeps the plain page, which stops asking once the branch decides" do
      request_record = send_order(accept: false)
      doc = page(request_record)
      expect([live?(doc), doc.at(".order-scene"), doc.at("[data-testid='order-steps']")]).to eq([true, nil, nil])
      before = version(request_record)

      Current.company = company
      OnlineOrders::AcceptService.call(request: request_record, user: cashier)
      expect(version(request_record)).not_to eq(before)

      request_record.reload.order.update_columns(picked_up_at: Time.current)
      doc = page(request_record)
      expect([live?(doc), doc.at(".order-scene"), doc.at("[data-testid='order-steps']")]).to eq([false, nil, nil])
      expect(doc.at("#online-order-status").text).to include("Confirmed", "will be delivered to you")
      expect(doc.at("[data-testid='expected-time']")).to be_present
    end

    it "never says the order is late" do
      request_record = send_order
      travel_to(request_record.decided_at + 61.minutes) do
        expect(page(request_record).at("[data-testid='running-late']")).to be_nil
      end
    end
  end
end
