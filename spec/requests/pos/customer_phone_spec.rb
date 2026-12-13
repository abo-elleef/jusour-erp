# frozen_string_literal: true

require "rails_helper"

RSpec::Matchers.define_negated_matcher :not_change, :change

# How the register asks for the customer on pickup and dine-in orders, per branch
# (Location::CUSTOMER_MODES). Under "prompt" Place order (pickup) and Charge (both)
# open a phone popup first; the cashier types the phone or skips in one press.
# "required" has no skip. "optional" never gets in the way: the popup opens only
# from its button (F6). Without a customer or a skip the order is not placed and
# no money is taken (Orders::SubmitService, Pos::PaymentsController).
RSpec.describe "The register asks for the customer", type: :request do
  include ActiveJob::TestHelper
  include Devise::Test::IntegrationHelpers

  let(:company) { create(:company) }
  let!(:branch) { create(:location, company: company, pickup_customer_mode: "prompt") }
  let(:cashier) { create(:user, company: company, role: "cashier") }
  let(:menu_item) { create(:menu_item, company: company) }

  before do
    Current.company = company
    LocationMenuItem.create!(location: branch, menu_item: menu_item, available: true)
    sign_in cashier
    open_drawer_for(cashier, location: branch)
  end

  def start_cart!
    post pos_order_items_path, params: { menu_item_id: menu_item.id }
    Current.company = company
    Order.find(session[:current_order_id])
  end

  def customer_phone(**params)
    patch pos_customer_phone_path, params: params
    Current.company = company
  end

  def pay!(order)
    post pos_payments_path, params: { order_id: order.id, payment_method: "cash",
                                      amount_pounds: (order.reload.total_cents / 100.0).to_s }
    Current.company = company
  end

  def to_table!
    patch pos_update_fulfillment_path, params: { order_type: "table", table_number: "4" }
    Current.company = company
  end

  it "shows the phone popup instead of placing straight away" do
    start_cart!
    get pos_path
    expect(response.body).to include('id="customer-phone-dialog"')
    expect(response.body).to include('data-testid="place-order-customer-gate"')
    expect(response.body).to include('data-customer-gate=true')
  end

  it "refuses to place a pickup order with neither a customer nor a skip" do
    order = start_cart!
    patch pos_submit_path
    Current.company = company

    expect(order.reload.status).to eq("draft")
    expect(flash[:alert]).to eq(I18n.t("order.submit.errors.customer_or_skip_required"))
  end

  it "takes no money from a pickup order with neither a customer nor a skip" do
    order = start_cart!
    expect { pay!(order) }.to not_change(Payment, :count)
    expect(order.reload.status).to eq("draft")
  end

  it "creates a customer from the phone alone and places the order" do
    order = start_cart!
    expect { customer_phone(phone: "0100 123-4567", next: "place") }.to change(Customer, :count).by(1)

    order.reload
    expect(order.customer.phone).to eq("01001234567")
    expect(order.customer.name).to be_nil
    expect(order.status).to eq("submitted")
    expect(order.customer_skip_reason).to be_nil
  end

  it "reuses an existing customer by phone and reopens the register on the payment modal" do
    existing = create(:customer, company: company, name: "Mona", phone: "01001234567")
    order = start_cart!

    expect { customer_phone(phone: "01001234567", next: "charge") }.not_to change(Customer, :count)

    expect(order.reload.customer).to eq(existing)
    expect(order.status).to eq("draft")
    expect(response).to redirect_to(pos_path(open_payment: 1))
  end

  it "goes back to the cart when opened from the button (F6)" do
    order = start_cart!
    customer_phone(phone: "01001234567", next: "stay")
    expect(order.reload.customer).to be_present
    expect(order.status).to eq("draft")
    expect(response).to redirect_to(pos_path)
  end

  it "keeps a typed name on a new customer" do
    order = start_cart!
    customer_phone(phone: "01009998887", name: "Karim", next: "charge")
    expect(order.reload.customer.name).to eq("Karim")
  end

  it "gives a name to an existing customer who had none" do
    nameless = create(:customer, company: company, name: nil, phone: "01001112223")
    order = start_cart!
    customer_phone(phone: "01001112223", name: "Samir", next: "charge")

    expect(order.reload.customer).to eq(nameless)
    expect(nameless.reload.name).to eq("Samir")
  end

  it "never renames a known customer" do
    named = create(:customer, company: company, name: "Mona", phone: "01001234567")
    order = start_cart!
    customer_phone(phone: "01001234567", name: "Someone else", next: "charge")

    expect(order.reload.customer).to eq(named)
    expect(named.reload.name).to eq("Mona")
  end

  it "places the order after a one-press skip" do
    order = start_cart!
    expect { customer_phone(skip: "1", next: "place") }.not_to change(Customer, :count)

    order.reload
    expect(order.customer_skip_reason).to eq("skipped")
    expect(order.status).to eq("submitted")
  end

  it "asks again when the phone is blank" do
    order = start_cart!
    customer_phone(phone: " ", next: "place")
    expect(order.reload.status).to eq("draft")
    expect(flash[:alert]).to eq(I18n.t("flash.pos.pickup_phone_required"))
  end

  it "drops the skip once a customer is attached later" do
    order = start_cart!
    customer_phone(skip: "1", next: "charge")
    customer = create(:customer, company: company, phone: "01005556667")
    patch "/pos/attach_customer", params: { customer_id: customer.id },
                                  headers: { "Accept" => "text/vnd.turbo-stream.html, text/html" }
    Current.company = company

    expect(order.reload.customer_skip_reason).to be_nil
  end

  it "attaches a customer picked from the search list and carries on" do
    picked = create(:customer, company: company, name: "Mona", phone: "01001234567")
    order = start_cart!
    expect { customer_phone(customer_id: picked.id, phone: "01001234567", next: "place") }.not_to change(Customer, :count)

    expect(order.reload.customer).to eq(picked)
    expect(order.status).to eq("submitted")
  end

  it "never makes a customer whose phone is a name" do
    order = start_cart!
    expect { customer_phone(phone: "Mona", next: "place") }.not_to change(Customer, :count)
    expect(order.reload.status).to eq("draft")
    expect(flash[:alert]).to eq(I18n.t("flash.pos.pickup_phone_required"))
  end

  context "when the branch makes the customer optional" do
    before { branch.update!(pickup_customer_mode: "optional") }

    it "places and charges straight away, with the popup only on its button" do
      order = start_cart!
      get pos_path
      expect(response.body).to include('id="customer-phone-dialog"')
      expect(response.body).to include('data-testid="customer-phone-button"')
      expect(response.body).not_to include('data-testid="place-order-customer-gate"')
      expect(response.body).not_to include("data-customer-gate=true")

      patch pos_submit_path
      expect(order.reload.status).to eq("submitted")
    end

    it "refuses a skip nobody asked for" do
      order = start_cart!
      customer_phone(skip: "1", next: "stay")
      expect(order.reload.customer_skip_reason).to be_nil
    end
  end

  context "when the branch turns the customer off" do
    before { branch.update!(pickup_customer_mode: "off") }

    it "shows no popup and no button" do
      order = start_cart!
      get pos_path
      expect(response.body).not_to include('id="customer-phone-dialog"')
      expect(response.body).not_to include('data-testid="customer-phone-button"')

      patch pos_submit_path
      expect(order.reload.status).to eq("submitted")
    end
  end

  context "when the branch requires the customer" do
    before { branch.update!(pickup_customer_mode: "required") }

    it "has no skip" do
      order = start_cart!
      customer_phone(skip: "1", next: "place")
      expect(order.reload.customer_skip_reason).to be_nil
      expect(order.status).to eq("draft")
    end

    it "refuses to place or charge without a customer" do
      order = start_cart!
      patch pos_submit_path
      Current.company = company
      expect(order.reload.status).to eq("draft")
      expect(flash[:alert]).to eq(I18n.t("order.submit.errors.customer_required"))

      expect { pay!(order) }.to not_change(Payment, :count)
    end
  end

  describe "dine-in" do
    before { branch.update!(pickup_customer_mode: "off", table_customer_mode: "prompt", table_service: true, table_count: 10) }

    it "sends the order to the kitchen without asking" do
      order = start_cart!
      to_table!
      patch pos_submit_path
      expect(order.reload.status).to eq("submitted")
    end

    it "asks at the bill: no money without a customer or a skip" do
      order = start_cart!
      to_table!
      get pos_path
      expect(response.body).to include("data-customer-gate=true")
      expect(response.body).not_to include('data-testid="place-order-customer-gate"')

      expect { pay!(order) }.to not_change(Payment, :count)

      customer_phone(skip: "1", next: "charge")
      expect(order.reload.customer_skip_reason).to eq("skipped")
      expect { pay!(order) }.to change(Payment, :count).by(1)
    end

    it "keeps the skip when the order stays dine-in, and drops it on delivery" do
      order = start_cart!
      to_table!
      customer_phone(skip: "1", next: "charge")
      expect(order.reload.customer_skip_reason).to eq("skipped")

      order.update!(order_type: "delivery", delivery_address: "Street 1")
      expect(order.reload.customer_skip_reason).to be_nil
    end
  end

  describe "linking after payment, from the order page" do
    before { branch.update!(pickup_customer_mode: "optional") }

    def paid_order!
      order = start_cart!
      pay!(order)
      order.reload
    end

    def link!(order, **params)
      patch link_customer_pos_order_path(order), params: params
      Current.company = company
    end

    it "offers the link on the order page while the drawer is open" do
      order = paid_order!
      expect(order.amount_due_cents).to eq(0)
      get pos_order_path(order)
      expect(response.body).to include('data-testid="order-link-customer"')
      expect(response.body).to include('id="customer-phone-dialog"')
    end

    it "links the customer and returns to the order" do
      order = paid_order!
      expect { link!(order, phone: "01007778889") }.to change(Customer, :count).by(1)
      expect(order.reload.customer.phone).to eq("01007778889")
      expect(response).to redirect_to(pos_order_path(order))
      expect(flash[:notice]).to be_present
    end

    it "awards the points a completed order missed" do
      order = paid_order!
      order.complete! unless order.completed?
      perform_enqueued_jobs
      Current.company = company

      link!(order, phone: "01007778889")
      customer = order.reload.customer
      expect(customer.loyalty_points).to be_positive
      expect(LoyaltyTransaction.where(order: order, transaction_type: "earned").count).to eq(1)
    end

    it "refuses once the drawer that took the money is closed" do
      order = paid_order!
      CashDrawerSession.where(id: order.payments.select(:cash_drawer_session_id)).update_all(status: "closed")

      link!(order, phone: "01007778889")
      expect(order.reload.customer).to be_nil
    end
  end

  describe "search as you type" do
    let!(:mona) { create(:customer, company: company, name: "Mona", phone: "01001234567") }
    let!(:mostafa) { create(:customer, company: company, name: "Mostafa", phone: "01121234500") }
    let!(:karim) { create(:customer, company: company, name: "Karim", phone: "01559998887", phone_secondary: "01000001234") }

    def search(q)
      get customers_search_path(format: :json, q: q)
      response.parsed_body
    end

    it "matches any part of a phone from 4 digits, primary or secondary" do
      expect(search("1234")["results"].map { |c| c["name"] }).to contain_exactly("Mona", "Mostafa", "Karim")
      expect(search("1234")["exact"]).to be_nil
    end

    it "does not search on fewer than 4 digits" do
      expect(search("010")["results"]).to be_empty
    end

    it "matches by name from 2 letters" do
      expect(search("mo")["results"].map { |c| c["name"] }).to eq(%w[Mona Mostafa])
    end

    it "returns the exact match for a full number, first in the list" do
      body = search("0100 1234567")
      expect(body["exact"]).to include("id" => mona.id, "name" => "Mona", "phone" => "01001234567")
      expect(body["results"].first["id"]).to eq(mona.id)
    end

    it "labels a nameless customer by phone, with a blank name to prefill" do
      mona.update!(name: nil)
      expect(search("01001234567")["exact"]).to include("name" => "", "label" => "01001234567")
    end

    it "has no exact match for a new full number" do
      expect(search("01099999999")).to eq("exact" => nil, "results" => [])
    end
  end
end
