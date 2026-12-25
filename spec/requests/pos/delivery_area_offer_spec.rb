# frozen_string_literal: true

require "rails_helper"

# An area's offer at the register: the customer pays less, the driver does not.
RSpec.describe "Delivery area offers at the register", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { create(:company) }
  let!(:branch) { create(:location, company: company) }
  let(:cashier) { create(:user, company: company, role: "cashier") }
  let!(:treasury) do
    Treasury.create!(company: company, name: "Till", treasury_type: "cash_drawer", balance_cents: 0, opening_balance_cents: 0)
  end
  let!(:maadi) do
    DeliveryArea.create!(company: company, location: branch, name: "Maadi", fee_cents: 3_000,
                         discount_type: "fixed_amount", discount_value: 20)
  end
  let!(:dokki) { DeliveryArea.create!(company: company, location: branch, name: "Dokki", fee_cents: 1_000) }
  let(:order) do
    create(:order, user: cashier, company: company, location: branch, status: "draft", order_type: "delivery",
                   delivery_address: "12 Nile St").tap do |o|
      create(:order_item, order: o)
      o.recalculate_totals!
    end
  end
  let!(:food) { order.total_cents }

  before do
    Current.company = company
    CashDrawerSession.create!(company: company, user: cashier, treasury: treasury, location: branch,
                              session_date: BusinessDay.today(location: branch), opening_float_cents: 0, status: "open")
    sign_in cashier
  end

  def pick(area, fee)
    patch delivery_fee_pos_order_path(order), params: { delivery_area_id: area&.id.to_s, delivery_fee_pounds: fee }
    order.reload
  end

  def pay(amount_cents, fee)
    post pos_payments_path, params: { order_id: order.id, payment_method: "cash", delivery_fee_pounds: fee,
                                      amount_pounds: (amount_cents / 100.0).to_s }
    order.reload
  end

  def expected_cash
    Accounting::SessionSalesSummary.for_session(cashier.open_cash_drawer_session(location: branch)).expected_cash_cents
  end

  it "charges the offer price and pays the driver the whole fee from the drawer" do
    pick(maadi, "10.00")
    expect(order).to have_attributes(delivery_fee_cents: 1_000, delivery_fee_discount_cents: 2_000, total_cents: food + 1_000)

    pay(food + 1_000, "10.00")
    expect(order).to be_fully_paid
    expect(expected_cash).to eq(food - 2_000)
  end

  it "pays the driver from the drawer when the offer makes delivery free" do
    maadi.update!(discount_type: "percentage", discount_value: 100)
    pick(maadi, "0.00")
    expect(order).to have_attributes(delivery_fee_cents: 0, delivery_fee_discount_cents: 3_000)
    pay(food, "")
    expect(order.delivery_fee_drawer_session).to be_present
    expect(expected_cash).to eq(food - 3_000)
  end

  it "records no discount for a fee the cashier typed" do
    pick(maadi, "25")
    expect(order).to have_attributes(delivery_fee_cents: 2_500, delivery_fee_discount_cents: 0)
  end

  it "keeps the promised offer when it ends before the money is taken" do
    pick(maadi, "10.00")
    maadi.update!(discount_ends_at: 2.days.ago)
    pay(food + 1_000, "10.00")
    expect(order.delivery_fee_discount_cents).to eq(2_000)
  end

  it "accepts the price of an offer that ended moments ago, not one long gone" do
    maadi.update!(discount_ends_at: 5.minutes.ago)
    expect(maadi.discount_behind(1_000)).to eq(2_000)
    maadi.update!(discount_ends_at: 2.hours.ago)
    expect(maadi.discount_behind(1_000)).to eq(0)
  end

  it "drops the offer with its area, or when the order stops being a delivery" do
    pick(maadi, "10.00")
    pick(dokki, "10.00")
    expect(order).to have_attributes(delivery_fee_cents: 1_000, delivery_fee_discount_cents: 0)

    pick(maadi, "10.00")
    order.update!(order_type: "pickup")
    expect(order).to have_attributes(delivery_fee_cents: 0, delivery_fee_discount_cents: 0, total_cents: food)
  end

  it "shows the offer in the register" do
    pick(maadi, "10.00")
    get pos_order_path(order)
    expect(response).to have_http_status(:ok)
    expect(response.body).to include(I18n.t("delivery_offer.discount", locale: :ar)).or include(I18n.t("delivery_offer.discount", locale: :en))
  end
end
