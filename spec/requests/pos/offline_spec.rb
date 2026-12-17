# frozen_string_literal: true

require "rails_helper"

RSpec.describe "POS offline mode", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { create(:company) }
  let!(:branch) { create(:location, company: company, name: "Downtown") }
  let(:cashier) { create(:user, company: company, role: "cashier") }
  let(:category) { create(:category, company: company, name: "Burgers") }
  let!(:burger) do
    create(:menu_item, company: company, category: category, name: "Burger", base_price_cents: 1000).tap do |item|
      LocationMenuItem.create!(location: branch, menu_item: item, available: true, price_override_cents: 1200)
    end
  end
  let!(:receipt_printer) do
    Printer.create!(company: company, location: branch, name: "Front", printer_type: "receipt",
                    connection_type: "network", host: "192.168.1.50", port: 9100, paper_width: "80mm", active: true)
  end
  let!(:kitchen_printer) do
    Printer.create!(company: company, location: branch, name: "Grill", printer_type: "kitchen", station: "Grill",
                    connection_type: "usb", host: "USB001", paper_width: "80mm", active: true).tap do |printer|
      PrinterMenuItem.create!(printer: printer, menu_item: burger)
    end
  end

  before do
    Current.company = company
    TaxRate.create!(company: company, name: "VAT", rate: 0.14, tax_category: "food", active: true)
  end

  context "when signed in as a cashier" do
    before do
      sign_in cashier
      patch pos_set_location_path, params: { location_id: branch.id }
    end

    it "serves the offline register shell with every label it needs" do
      get pos_offline_path

      expect(response).to have_http_status(:ok)
      expect(response.headers["Cache-Control"]).to include("no-store")
      expect(response.body).to include('data-controller="offline-pos"')
      expect(response.body).to include("fulfillment")
      labels = JSON.parse(Nokogiri::HTML(response.body).at("[data-controller='offline-pos']")["data-offline-pos-labels-value"])
      expect(labels).to include("upsell_title" => I18n.t("pos.upsell.title"), "upsell_continue" => I18n.t("pos.upsell.continue"))
      # No Stripe, no websocket: both need the internet.
      expect(response.body).not_to include("js.stripe.com")
      expect(response.body).not_to include("turbo-cable-stream-source")
    end

    it "hands out a snapshot with the branch's menu, tax and printers" do
      get pos_offline_snapshot_path, as: :json

      expect(response).to have_http_status(:ok)
      body = response.parsed_body
      item = body["menu"]["items"].sole
      expect(item).to include("name" => "Burger", "price_cents" => 1200, "tax_category" => "food")
      expect(body["menu"]["categories"].map { |c| c["name"] }).to eq(["Burgers"])
      expect(body["tax_rates"]).to eq([{ "tax_category" => "food", "rate" => "0.14" }])
      expect(body["user"]["id"]).to eq(cashier.id)
      expect(body["csrf_token"]).to be_present
      expect(body["agent"]).to include("url", "token")
      expect(body["printers"]["receipt"]).to include("host" => "192.168.1.50", "connection" => "network")
      station = body["printers"]["stations"].sole
      expect(station).to include("station" => "Grill", "connection" => "usb", "menu_item_ids" => [burger.id])
    end

    it "carries the upsell rules, and accepts an order with its upsell record" do
      rule = UpsellRule.create!(company: company, menu_item: burger)

      get pos_offline_snapshot_path, as: :json
      expect(response.parsed_body["upsell_rules"].sole).to include("id" => rule.id, "menu_item_id" => burger.id)

      post pos_offline_orders_path, params: { order: {
        client_uuid: SecureRandom.uuid, offline_number: "OFF-9", user_id: cashier.id, location_id: branch.id,
        order_type: "pickup", tendered_cents: 2000,
        items: [{ menu_item_id: burger.id, quantity: 1, unit_price_cents: 1200 }],
        upsell: { shown: [rule.id], accepted: [rule.id] }
      } }, as: :json

      expect(response).to have_http_status(:created)
      Current.company = company
      expect(UpsellEvent.sole).to have_attributes(upsell_rule_id: rule.id, accepted_at: be_present)
    end

    it "accepts an order and answers a repeat with the same order" do
      order_params = {
        client_uuid: SecureRandom.uuid, offline_number: "OFF-1", user_id: cashier.id, location_id: branch.id,
        order_type: "pickup", tendered_cents: 2000,
        items: [{ menu_item_id: burger.id, quantity: 1, unit_price_cents: 1200 }]
      }

      post pos_offline_orders_path, params: { order: order_params }, as: :json
      expect(response).to have_http_status(:created)
      first = response.parsed_body
      expect(first).to include("success" => true, "duplicate" => false)

      expect { post pos_offline_orders_path, params: { order: order_params }, as: :json }.not_to change(Order, :count)
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to include("duplicate" => true, "order_id" => first["order_id"])
    end

    # The browser sends these; a permit list that drops them turns every
    # InstaPay / Vodafone Cash sale into cash and loses the driver's fee.
    it "keeps the payment method and the delivery fee the register sent" do
      post pos_offline_orders_path, params: { order: {
        client_uuid: SecureRandom.uuid, offline_number: "OFF-A2", user_id: cashier.id, location_id: branch.id,
        order_type: "delivery", customer_name: "Mona", customer_phone: "01012345678", delivery_address: "12 Nile St",
        delivery_fee_cents: 2500, payment_method: "instapay",
        items: [{ menu_item_id: burger.id, quantity: 1, unit_price_cents: 1200 }]
      } }, as: :json

      expect(response).to have_http_status(:created)
      order = Order.find(response.parsed_body["order_id"])
      expect(order.delivery_fee_cents).to eq(2500)
      expect(order.total_cents).to eq(1200 + 168 + 2500)
      expect(order.payments.sole).to have_attributes(payment_method: "instapay", amount_cents: 1200 + 168 + 2500)
    end

    # 4 hot of 12: a dropped count saves one piece of each, so both the price of
    # a paid choice and the stock it uses come off short.
    it "keeps how many pieces each choice of a split group got" do
      spice = ModifierGroup.create!(company: company, name: "Hot or cold", split: true)
      hot = spice.modifiers.create!(company: company, name: "Hot", position: 0, price_adjustment_cents: 100)
      cold = spice.modifiers.create!(company: company, name: "Cold", position: 1)
      burger.menu_item_modifier_groups.create!(modifier_group: spice, position: 0, split_count: 12)

      post pos_offline_orders_path, params: { order: {
        client_uuid: SecureRandom.uuid, offline_number: "OFF-A3", user_id: cashier.id, location_id: branch.id,
        order_type: "pickup", tendered_cents: 2000,
        items: [{ menu_item_id: burger.id, quantity: 1, unit_price_cents: 1200, modifiers: [
          { id: hot.id, name: "Hot", price_adjustment_cents: 100, quantity: 4 },
          { id: cold.id, name: "Cold", price_adjustment_cents: 0, quantity: 8 }
        ] }]
      } }, as: :json

      expect(response).to have_http_status(:created)
      order = Order.find(response.parsed_body["order_id"])
      expect(order.order_items.sole.order_item_modifiers.to_h { |m| [m.name, m.quantity] }).to eq("Hot" => 4, "Cold" => 8)
      expect(order.subtotal_cents).to eq(1200 + (4 * 100))
    end

    describe "carrying the open order over when the internet drops" do
      before { open_drawer_for(cashier, location: branch) }

      def handoffs
        Nokogiri::HTML(response.body).css("script[data-offline-handoff]").map { |el| JSON.parse(el.text) }
      end

      it "renders the order on the register, unpriced, wherever the page refreshes" do
        post pos_order_items_path, params: { menu_item_id: burger.id, quantity: 2, notes: "no onions" }
        get pos_path

        copies = handoffs
        expect(copies.size).to eq(2)
        order = copies.first["order"]
        draft = Order.find(order["server_order_id"])
        expect(order).to include("order_number" => draft.display_number, "user_id" => cashier.id, "order_type" => draft.order_type)
        expect(order["items"]).to eq([{ "menu_item_id" => burger.id, "combo_id" => nil, "quantity" => 2,
                                        "notes" => "no onions", "modifier_ids" => [],
                                       "modifier_quantities" => {} }])
        expect(copies.first["rendered_at"]).to be_a(Integer)
      end

      it "hands nothing over for an empty cart or an order already paid toward" do
        get pos_path
        expect(handoffs.map { |copy| copy["order"] }.uniq).to eq([nil])

        post pos_order_items_path, params: { menu_item_id: burger.id }
        Order.draft.sole.payments.create!(payment_method: "cash", amount_cents: 100, tip_cents: 0,
                                          status: "completed", processed_by_user: cashier)
        get pos_path
        expect(handoffs.map { |copy| copy["order"] }.uniq).to eq([nil])
      end

      it "discards the online draft once the offline sale reaches the server" do
        post pos_order_items_path, params: { menu_item_id: burger.id }
        draft = Order.draft.sole

        post pos_offline_orders_path, params: { order: {
          client_uuid: SecureRandom.uuid, offline_number: "OFF-2", user_id: cashier.id, location_id: branch.id,
          order_type: "pickup", tendered_cents: 2000, replaces_order_id: draft.id,
          items: [{ menu_item_id: burger.id, quantity: 1, unit_price_cents: 1200 }]
        } }, as: :json

        expect(response).to have_http_status(:created)
        expect(Order.exists?(draft.id)).to be(false)
      end
    end

    it "explains a refusal instead of failing silently" do
      post pos_offline_orders_path, params: { order: { client_uuid: SecureRandom.uuid, items: [] } }, as: :json

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.parsed_body["errors"]).to be_present
    end
  end

  it "answers a signed-out snapshot request with 401, which the browser reads as 'sign in again'" do
    get pos_offline_snapshot_path, as: :json

    expect(response).to have_http_status(:unauthorized)
  end

  it "keeps the page away from people without POS access" do
    sign_in create(:user, company: company, role: "kitchen")

    get pos_offline_snapshot_path, as: :json
    expect(response).to have_http_status(:forbidden)

    post pos_offline_orders_path, params: { order: { client_uuid: SecureRandom.uuid } }, as: :json
    expect(response).to have_http_status(:forbidden)
  end
end
