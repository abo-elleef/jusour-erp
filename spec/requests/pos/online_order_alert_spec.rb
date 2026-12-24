# frozen_string_literal: true

require "rails_helper"

RSpec.describe "POS online order alert", type: :request do
  include Devise::Test::IntegrationHelpers
  include ActionCable::TestHelper

  let(:company) { create(:company) }
  let!(:branch) { online_branch(company) }
  let(:cashier) { create(:user, company: company, role: "cashier") }
  let(:item) { create(:menu_item, company: company, name: "Koshary", base_price_cents: 5_000) }
  let(:online_request) { OnlineOrders::SubmitService.call(location: branch, params: online_params(item: item)).request }

  before do
    Current.company = company
    create(:location_menu_item, location: branch, menu_item: item, available: true)
    sign_in cashier
    open_drawer_for(cashier, location: branch)
    get pos_path
  end

  def alert_on(path)
    get path
    Nokogiri::HTML(response.body).at("#online-order-alert")
  end

  def stream(locale) = OnlineOrders::Broadcast.alert_stream_name(branch, locale)

  it "puts the waiting order on every POS page, with a panel while nobody has opened it" do
    online_request

    [pos_path, pos_orders_path, pos_shift_path].each do |path|
      alert = alert_on(path)
      expect(alert.at("[data-testid=online-order-bar]").text).to include("Mona")
      expect(alert.at("[data-testid=online-order-panel] a:not([data-more])")["href"]).to eq(pos_online_order_request_path(online_request))
    end
  end

  it "is empty when nothing waits" do
    expect(alert_on(pos_path).css("[data-token]")).to be_empty
  end

  it "keeps the bar but drops the panel on every register once a cashier opens the order" do
    online_request
    expect { get pos_online_order_request_path(online_request) }
      .to have_broadcasted_to(stream(:ar)).once.and have_broadcasted_to(stream(:en)).once
    expect(online_request.reload.opened_at).to be_present

    alert = alert_on(pos_path)
    expect(alert.at("[data-testid=online-order-bar]")).to be_present
    expect(alert.at("[data-testid=online-order-panel]")).to be_nil

    expect { get pos_online_order_request_path(online_request) }.not_to have_broadcasted_to(stream(:ar))
  end

  it "holds other panels back while a cashier answers an order, not once it is decided" do
    get pos_online_order_request_path(online_request)
    expect(Nokogiri::HTML(response.body).at("[data-pos-busy]")).to be_present

    patch reject_pos_online_order_request_path(online_request), params: { reason: "other" }
    get pos_online_order_request_path(online_request)
    expect(Nokogiri::HTML(response.body).at("[data-pos-busy]")).to be_nil
  end

  it "does not count a hover prefetch as opening it" do
    get pos_online_order_request_path(online_request), headers: { "X-Sec-Purpose" => "prefetch" }

    expect(online_request.reload.opened_at).to be_nil
  end

  it "leaves the registers once the order is decided" do
    online_request
    expect { patch reject_pos_online_order_request_path(online_request), params: { reason: "other" } }
      .to have_broadcasted_to(stream(:ar))

    expect(alert_on(pos_path).css("[data-token]")).to be_empty
  end

  it "puts orders nobody opened before older ones already opened" do
    online_request.mark_opened!
    newer = OnlineOrders::SubmitService.call(location: branch, params: online_params(item: item)).request
    newer.update_columns(created_at: 1.minute.from_now)

    expect(OnlineOrderRequest.for_alert(branch).to_a).to eq([newer, online_request])
  end

  it "does not show another branch's orders" do
    other = create(:location, company: company)
    online_request.update_columns(location_id: other.id)

    expect(alert_on(pos_path).css("[data-token]")).to be_empty
  end

  it "speaks each register's language, whatever language the customer ordered in" do
    payloads = capture_broadcasts(stream(:ar)) { I18n.with_locale(:en) { online_request } }

    expect(payloads.last.to_s).to include(I18n.t("pos.online_orders.alert.title", locale: :ar))
  end

  it "sends the current alert and badge after the live connection was down" do
    online_request
    get live_alert_pos_online_order_requests_path, headers: { "Accept" => "text/vnd.turbo-stream.html" }

    expect(response.media_type).to eq("text/vnd.turbo-stream.html")
    expect(response.body).to include("Mona", 'target="online-order-alert"', 'target="online-orders-badge"')
  end
end
