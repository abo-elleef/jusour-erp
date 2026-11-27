# frozen_string_literal: true

require "rails_helper"

RSpec.describe Accounting::MenuItemTrendsService do
  let(:company) { create(:company) }
  let(:user) { create(:user, company: company, wages_account_code: 2501) }
  let(:branch) { create(:location, company: company, name: "Maadi") }
  let(:other_branch) { create(:location, company: company, name: "Zamalek") }
  let(:mains) { create(:category, company: company, name: "Mains") }
  let(:sides) { create(:category, company: company, name: "Sides") }

  # A Saturday: the week judged is Sat 21 Nov – Fri 27 Nov, the usual is the four
  # weeks from Sat 24 Oct, and today is the running week.
  let(:as_of) { Date.new(2026, 11, 28) }
  let(:current_week) { Date.new(2026, 11, 21) }
  let(:baseline_weeks) { [Date.new(2026, 10, 24), Date.new(2026, 10, 31), Date.new(2026, 11, 7), Date.new(2026, 11, 14)] }

  def item(name, category: mains, available: true)
    create(:menu_item, company: company, name: name, category: category, available: available)
  end

  def sell(menu_item, units, on:, location: branch, status: "completed", staff_meal_user: nil)
    order = create(:order, user: user, company: company, location: location, status: status,
                           business_date: on, staff_meal_user: staff_meal_user)
    create(:order_item, order: order, menu_item: menu_item, quantity: units, unit_price_cents: 1000)
  end

  def call(**opts) = described_class.new(as_of: as_of, location_id: branch.id, **opts).call
  def by_name(result) = result.rows.index_by(&:name)

  before { Current.company = company }

  context "with four usual weeks and a judged week" do
    let!(:burger) { item("Burger") }
    let!(:fries)  { item("Fries", category: sides) }
    let!(:tea)    { item("Tea") }
    let!(:soup)   { item("Soup") }
    let!(:cake)   { item("Cake") }
    let!(:salad)  { item("Salad", category: sides) }
    let!(:water)  { item("Water", category: sides) }
    let!(:retired) { item("Retired", available: false) }

    before do
      baseline_weeks.each do |week|
        day = week + 2
        sell(burger, 20, on: day)
        sell(fries, 20, on: day)
        sell(tea, 20, on: day)
        sell(soup, 15, on: day)
        sell(water, 1, on: day)
      end
      day = current_week + 2
      sell(burger, 40, on: day)
      sell(fries, 20, on: day)
      sell(tea, 6, on: day)
      sell(cake, 12, on: day)
      sell(water, 1, on: day)
      sell(burger, 5, on: as_of)
    end

    it "puts every item in its bucket by its move in share of units sold" do
      result = call

      expect(result.warm_up).to be(false)
      expect(by_name(result).transform_values(&:bucket)).to eq(
        "Burger" => "rising", "Fries" => "steady", "Tea" => "declining", "Soup" => "stopped",
        "Cake" => "new", "Salad" => "no_sales", "Water" => "low_volume"
      )
      expect(result.counts).to eq("rising" => 1, "declining" => 1, "stopped" => 1, "new" => 1,
                                  "no_sales" => 1, "low_volume" => 1, "steady" => 1)
      expect(result.rows.map(&:name).first(3)).to eq(%w[Burger Tea Soup])
    end

    it "reports units, units per open day, mix and the change" do
      burger_row = by_name(call)["Burger"]

      expect(burger_row.units).to eq(40)
      expect(burger_row.baseline_units).to eq(80)
      expect(burger_row.per_day).to eq(40.0)
      expect(burger_row.baseline_per_day).to eq(20.0)
      expect(burger_row.mix_pct.round(1)).to eq(50.6)
      expect(burger_row.baseline_mix_pct.round(1)).to eq(26.3)
      expect(burger_row.change_pct.round).to eq(92)
      expect(burger_row.series.last(5)).to eq([20.0, 20.0, 20.0, 20.0, 40.0])
    end

    it "shows the running week as so far without judging it" do
      result = call

      expect(by_name(result)["Burger"].so_far_units).to eq(5)
      expect(result.current_range).to eq(current_week..Date.new(2026, 11, 27))
      expect(result.baseline_range).to eq(baseline_weeks.first..Date.new(2026, 11, 20))
      expect(result.running_range).to eq(as_of..as_of)
    end

    it "leaves out staff meals, orders not completed and other branches" do
      sell(burger, 100, on: current_week + 3, staff_meal_user: user)
      sell(tea, 100, on: current_week + 3, status: "cancelled")
      sell(tea, 100, on: current_week + 3, location: other_branch)

      rows = by_name(call)
      expect(rows["Burger"].units).to eq(40)
      expect(rows["Tea"].units).to eq(6)
    end

    it "divides by open days, so a busier day count does not read as growth" do
      sell(fries, 20, on: current_week + 4)

      fries_row = by_name(call)["Fries"]
      expect(fries_row.units).to eq(40)
      expect(fries_row.per_day).to eq(20.0)
    end

    it "does not count a day with only item-less orders as open" do
      create(:order, user: user, company: company, location: branch, status: "completed", business_date: current_week + 5)

      expect(by_name(call)["Fries"].per_day).to eq(20.0)
    end

    it "narrows to one category, computing mix within it" do
      rows = by_name(call(category_id: sides.id))

      expect(rows.keys).to contain_exactly("Fries", "Salad", "Water")
      expect(rows["Fries"].mix_pct.round(1)).to eq(95.2)
    end

    it "narrows to one bucket and keeps the counts of all" do
      result = described_class.new(as_of: as_of, location_id: branch.id).call(bucket: "declining")

      expect(result.rows.map(&:name)).to eq(["Tea"])
      expect(result.counts["rising"]).to eq(1)
    end
  end

  context "when the whole restaurant has a slow week" do
    let!(:burger) { item("Burger") }
    let!(:fries) { item("Fries") }

    before do
      baseline_weeks.each do |week|
        sell(burger, 30, on: week + 1)
        sell(fries, 20, on: week + 1)
      end
      sell(burger, 15, on: current_week + 1)
      sell(fries, 10, on: current_week + 1)
    end

    it "keeps items steady when their share did not move" do
      expect(by_name(call).transform_values(&:bucket)).to eq("Burger" => "steady", "Fries" => "steady")
    end
  end

  context "with fewer usual weeks than the comparison needs" do
    let!(:burger) { item("Burger") }
    let!(:fries) { item("Fries") }
    let!(:salad) { item("Salad") }

    before do
      baseline_weeks.last(2).each { |week| sell(burger, 5, on: week + 1) }
      sell(fries, 30, on: current_week + 1)
      sell(burger, 10, on: current_week + 1)
    end

    it "warms up: ranks by units and flags only items not selling" do
      result = call

      expect(result.warm_up).to be(true)
      expect(result.baseline_periods_with_sales).to eq(2)
      expect(result.rows.map(&:name)).to eq(%w[Fries Burger Salad])
      expect(result.rows.map(&:bucket)).to eq([nil, nil, "no_sales"])
    end
  end

  context "when monthly" do
    let!(:burger) { item("Burger") }

    before do
      sell(burger, 20, on: Date.new(2026, 10, 26))
      sell(burger, 7, on: Date.new(2026, 11, 2))
    end

    it "judges the last complete calendar month" do
      result = call(period: "month")

      expect(result.current_range).to eq(Date.new(2026, 10, 1)..Date.new(2026, 10, 31))
      expect(result.baseline_range).to eq(Date.new(2026, 7, 1)..Date.new(2026, 9, 30))
      burger_row = by_name(result)["Burger"]
      expect(burger_row.units).to eq(20)
      expect(burger_row.so_far_units).to eq(7)
      expect(result.warm_up).to be(true)
    end
  end
end
