# frozen_string_literal: true

require "rails_helper"

RSpec.describe Accounting::DaySummaryService do
  let(:company) { create(:company, timezone: "Cairo") }
  let(:north) { create(:location, company: company, name: "North") }
  let(:south) { create(:location, company: company, name: "South") }
  let(:sara) { create(:user, company: company, name: "Sara") }
  let(:omar) { create(:user, company: company, name: "Omar") }
  let(:drinks) { create(:category, company: company, name: "Drinks") }
  let(:food) { create(:category, company: company, name: "Food") }
  let(:tea) { create(:menu_item, company: company, category: drinks, name: "Tea") }
  let(:burger) { create(:menu_item, company: company, category: food, name: "Burger") }
  let(:till) { Treasury.create!(company: company, name: "Till", treasury_type: "cash_drawer", balance_cents: 0, opening_balance_cents: 0) }

  let(:day) { Date.new(2026, 11, 27) }

  def sell(item, units, on:, by: sara, at: north, price: 1000, method: "cash")
    total = units * price
    order = create(:order, user: by, company: company, location: at, status: "completed", business_date: on,
                           subtotal_cents: total, total_cents: total, placed_at: on.in_time_zone.change(hour: 14))
    create(:order_item, order: order, menu_item: item, quantity: units, unit_price_cents: price)
    create(:payment, order: order, amount_cents: total, payment_method: method)
    order
  end

  def drawer(user, status:, variance: nil, at: north)
    CashDrawerSession.create!(company: company, user: user, treasury: till, location: at, session_date: day,
                              opening_float_cents: 0, status: status, variance_cents: variance,
                              counted_cash_cents: variance && 10_000 + variance,
                              closed_at: status == "open" ? nil : day.in_time_zone.change(hour: 23))
  end

  before { Current.company = company }

  around { |example| Time.use_zone("Cairo") { example.run } }

  it "compares the day with yesterday and the same day last week" do
    sell(burger, 3, on: day)              # 30.00
    sell(tea, 2, on: day, by: omar)       # 20.00
    sell(burger, 2, on: day - 1)          # 20.00
    sell(burger, 5, on: day - 7)          # 50.00

    result = described_class.call(date: day)

    expect(result.today.net_cents).to eq(5_000)
    expect(result.today.orders).to eq(2)
    expect(result.yesterday.net_cents).to eq(2_000)
    expect(result.last_week.net_cents).to eq(5_000)
    expect(result.best_cashier.name).to eq("Sara")
    expect(result.categories.map { |c| c[:category] }).to eq(%w[Food Drinks])
    expect(result.payments).to eq([["cash", 5_000]])
    expect(result).to be_anything
  end

  it "names the items that moved most against the same day last week" do
    sell(burger, 2, on: day)
    sell(tea, 9, on: day)
    sell(burger, 8, on: day - 7)
    sell(tea, 1, on: day - 7)

    result = described_class.call(date: day)

    expect(result.rising.map { |m| [m.name, m.change] }).to eq([["Tea", 8]])
    expect(result.falling.map { |m| [m.name, m.change] }).to eq([["Burger", -6]])
  end

  it "tells each drawer's outcome" do
    drawer(sara, status: "counted", variance: -500)
    drawer(omar, status: "counted", variance: 0)
    drawer(create(:user, company: company), status: "open")

    result = described_class.call(date: day)

    expect(result.drawers.map(&:outcome)).to eq(%w[short balanced open])
    expect(result.short_drawers.first.variance_cents).to eq(-500)
    expect(result).to be_anything
  end

  it "only counts the branches it is given" do
    sell(burger, 3, on: day, at: north)
    sell(burger, 4, on: day, at: south)
    drawer(sara, status: "open", at: south)

    result = described_class.call(date: day, location_ids: [north.id])

    expect(result.today.net_cents).to eq(3_000)
    expect(result.branches.map { |b| b.location.name }).to eq(["North"])
    expect(result.drawers).to be_empty
  end

  it "has nothing to say about a day with no sale and no drawer" do
    expect(described_class.call(date: day)).not_to be_anything
  end
end
