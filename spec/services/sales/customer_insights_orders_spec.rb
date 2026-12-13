# frozen_string_literal: true

require "rails_helper"

# Client insights for a restaurant: read from completed orders that carry a
# customer (source: :orders), on their business day, net of discount and
# refunds, without the delivery fee.
RSpec.describe Sales::CustomerInsightsService, "source: :orders" do
  let(:company) { create(:company, business_type: "restaurant") }
  let(:owner) { create(:user, :owner, company: company) }
  let(:branch) { create(:location, company: company, name: "Downtown") }
  let(:today) { Date.new(2026, 6, 15) }

  before { Current.company = company }

  def guest(name) = create(:customer, company: company, name: name)

  def order(customer, date, cents, status: "completed", type: "delivery", discount: 0, delivery_fee: 0)
    o = create(:order, company: company, user: owner, location: branch)
    o.update_columns(customer_id: customer&.id, status: status, order_type: type, business_date: date,
                     subtotal_cents: cents, discount_cents: discount, delivery_fee_cents: delivery_fee,
                     total_cents: cents - discount + delivery_fee)
    o
  end

  def refund(order, cents)
    create(:payment, order: order, amount_cents: order.total_cents).update_columns(status: "partially_refunded",
                                                                                   refunded_amount_cents: cents)
  end

  def service(from = Date.new(2026, 1, 1), to = Date.new(2026, 6, 1), **opts)
    described_class.new(from, to, today: today, source: :orders, **opts)
  end

  it "classifies customers by their completed orders, by business day" do
    ali = guest("Ali")
    order(ali, Date.new(2026, 1, 31), 10_000)
    order(ali, Date.new(2026, 2, 1), 5_000)
    order(guest("Sara"), Date.new(2026, 2, 10), 7_000)

    jan, feb = service.monthly.first(2)
    expect([jan.active, jan.new_count]).to eq([1, 1])
    expect([feb.active, feb.new_count, feb.returning]).to eq([2, 1, 1])
    expect(feb.existing_sales_cents).to eq(5_000)
    expect(feb.new_sales_cents).to eq(7_000)
  end

  it "ignores drafts, open and cancelled orders and orders with no customer" do
    ali = guest("Ali")
    order(ali, Date.new(2026, 3, 1), 1_000, status: "draft")
    order(ali, Date.new(2026, 3, 1), 1_000, status: "submitted")
    order(ali, Date.new(2026, 3, 1), 1_000, status: "cancelled")
    order(nil, Date.new(2026, 3, 1), 1_000)

    expect(service.monthly.sum(&:active)).to eq(0)
  end

  it "counts subtotal less discount less refunds, without the delivery fee" do
    ali = guest("Ali")
    first = order(ali, Date.new(2026, 4, 5), 10_000, discount: 1_000, delivery_fee: 2_500)
    refund(first, 500)

    april = service.monthly.find { |r| r.month == Date.new(2026, 4, 1) }
    expect(april.new_sales_cents).to eq(8_500)
    expect(service.members("new", Date.new(2026, 4, 1)).first.lifetime_cents).to eq(8_500)
  end

  it "filters by order type" do
    ali = guest("Ali")
    order(ali, Date.new(2026, 5, 1), 1_000, type: "pickup")
    order(guest("Sara"), Date.new(2026, 5, 1), 1_000, type: "delivery")

    may = service(order_type: "pickup").monthly.find { |r| r.month == Date.new(2026, 5, 1) }
    expect(may.active).to eq(1)
    expect(service(order_type: "pickup").members("new", Date.new(2026, 5, 1)).map { |r| r.customer.name }).to eq(["Ali"])
  end

  describe "#at_risk" do
    # Ordered every 7 days, last on 2026-05-20: 26 days quiet > 2 × 7.
    let!(:regular) do
      guest("Regular").tap { |c| [6, 13, 20].each { |d| order(c, Date.new(2026, 5, d), 1_000) } }
    end

    it "flags an overdue regular and links their last order" do
      rows = service.at_risk
      expect(rows.map { |r| r.customer.name }).to eq(["Regular"])
      expect(rows.first.usual_gap_days).to eq(7)
      last = Order.where(customer_id: regular.id).order(:business_date).last
      expect(rows.first.last_invoice_id).to eq(last.id)
    end

    it "calls them lost after the chosen number of days" do
      expect(service.at_risk(lost_after: 30).first.lost).to be(false)
      expect(service.at_risk(lost_after: 14).first.lost).to be(true)
    end

    it "uses the restaurant choices and defaults" do
      expect(service.lost_after_choices).to eq([14, 30, 60, 90])
      expect(service.within_choices).to eq([1, 3, 6])
      expect([service.default_lost_after, service.default_within]).to eq([30, 3])
      # Last order 26 days ago: inside a 1-month window; gone 2 months on.
      expect(service.at_risk(within: 1).size).to eq(1)
      later = described_class.new(Date.new(2026, 1, 1), Date.new(2026, 6, 1), today: Date.new(2026, 8, 1), source: :orders)
      expect(later.at_risk(within: 1)).to be_empty
    end
  end

  it "breaks new customers down by the type and branch of their first order" do
    ali = guest("Ali")
    order(ali, Date.new(2026, 3, 1), 1_000, type: "pickup")
    order(ali, Date.new(2026, 3, 9), 1_000, type: "delivery")
    order(guest("Sara"), Date.new(2026, 3, 2), 2_000, type: "delivery")

    data = service.new_client_breakdowns
    expect(data[:by_order_type].to_h { |r| [r.key, r.count] }).to eq("pickup" => 1, "delivery" => 1)
    expect(data[:by_branch].map { |r| [r.name, r.count, r.sales_cents] }).to eq([["Downtown", 2, 4_000]])
  end
end
