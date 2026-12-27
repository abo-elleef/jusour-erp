# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Admin::Inventory valued reports", type: :request do
  include Devise::Test::IntegrationHelpers
  include ActiveSupport::Testing::TimeHelpers

  let(:company) { create(:company) }
  let(:owner) { create(:user, :owner, company: company) }
  let(:category) { create(:ingredient_category, company: company) }
  let(:location) { create(:location, company: company) }
  let(:flour) { create(:ingredient, company: company, ingredient_category: category, name: "Report Flour") }

  before do
    Current.company = company
    sign_in owner
    flour.ingredient_locations.create!(location: location, quantity_on_hand: 0, reorder_threshold: 5, max_quantity: 10)
    StockAdjustment.create!(ingredient: flour, user: owner, location: location, quantity_delta: 3,
      adjustment_type: "manual_add", unit_cost_cents: 250)
  end

  dates = { start_date: Date.current.beginning_of_month, end_date: Date.current }
  {
    item_card: dates, count_history: dates, adjustments: dates, stock_levels: { status: "all" },
    stagnant_items: { days: 1 }, turnover: dates
  }.each do |report, query|
    it "renders #{report} with the item, as CSV, and as a print view" do
      path = "/admin/inventory/reports/#{report}"

      get path, params: query
      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include("translation missing")

      get "#{path}.csv", params: query
      expect(response).to have_http_status(:ok)
      expect(response.media_type).to eq("text/csv")

      get path, params: query.merge(print: 1)
      expect(response.body).to include('data-controller="auto-print"')
    end
  end

  it "groups count differences by the reason the counter picked" do
    take = StockTake.create!(company: company, user: owner, location: location, status: "completed", items_hand_picked: true)
    take.stock_take_items.create!(ingredient: flour, expected_quantity: 3, counted_quantity: 1, variance: -2, reason: "theft_missing")
    StockAdjustment.create!(ingredient: flour, user: owner, location: location, quantity_delta: -2,
      adjustment_type: "cycle_count_correction", unit_cost_cents: 250, source: take)
    StockAdjustment.create!(ingredient: flour, user: owner, location: location, quantity_delta: 1,
      adjustment_type: "cycle_count_correction", unit_cost_cents: 250)

    get "/admin/inventory/reports/adjustments", params: dates
    rows = Nokogiri::HTML(response.body).css("[data-testid=by-reason-row]").map { |tr| tr.css("td").map { |td| td.text.squish } }
    expect(rows).to eq([
      [I18n.t("inventory.stock_takes.reasons.theft_missing", locale: :ar), "1", "0.00", "5.00"],
      [I18n.t("inventory.stock_takes.reasons.not_recorded", locale: :ar), "1", "2.50", "0.00"]
    ])
  end

  it "shows one item's card with its opening, movements and totals" do
    get "/admin/inventory/reports/item_card", params: dates.merge(ingredient_id: flour.id)

    expect(response.body).to include("Report Flour")
    expect(response.body).to include(I18n.t("inventory.reports.item_card.opening"))
  end

  describe "item card for an item counted in packs" do
    before do
      bag = Unit.find_or_create_by!(name: "bag", company: company)
      flour.ingredient_units.create!(unit: "bag", base_units_per_unit: 12)
      flour.reload.update!(count_unit_id: bag.id)
      StockAdjustment.create!(ingredient: flour, user: owner, location: location, quantity_delta: 27,
        adjustment_type: "manual_add", unit_cost_cents: 250)
    end

    def cells(row) = row.css("td").map { |td| td.text.squish }

    it "shows movements, balance and unit cost in the count unit" do
      get "/admin/inventory/reports/item_card", params: dates.merge(ingredient_id: flour.id)

      rows = Nokogiri::HTML(response.body).css("tbody tr").map { |tr| cells(tr) }
      # 27 = 2 bags + 3; balance 3 + 27 = 30 = 2 bags + 6; 2.50 x 12 = 30.00 a bag; value unchanged.
      expect(rows.last[3]).to match(/\A2bag\+3/)
      expect(rows.last[5]).to match(/\A2bag\+6/)
      expect(rows.last[6..7]).to eq(["30.00", "67.50"])
    end

    it "shows the summary in the count unit" do
      get "/admin/inventory/reports/item_card", params: dates

      row = Nokogiri::HTML(response.body).at("tbody tr")
      # item, unit, opening, in, out, closing
      expect(cells(row)[1]).to eq("bag")
      expect(cells(row)[5]).to eq("2.5")
      expect(row.at("[data-sort-key=closing] span")["title"]).to start_with("2 bag + 6 ")
      expect(row.at("[data-sort-key=closing]")["data-sort-value"].to_d).to eq(2.5)
    end

    it "never shows a small amount as zero" do
      StockAdjustment.create!(ingredient: flour, user: owner, location: location, quantity_delta: -0.05,
        adjustment_type: "manual_remove", unit_cost_cents: 250)
      get "/admin/inventory/reports/item_card", params: dates

      out = Nokogiri::HTML(response.body).at("tbody tr [data-sort-key=out] span")
      expect(out.text).to eq("0.0042")
    end

    it "exports both views in the count unit" do
      get "/admin/inventory/reports/item_card.csv", params: dates.merge(ingredient_id: flour.id)
      expect(response.body).to include(",2.25,,2.5,30.00,67.50,")

      get "/admin/inventory/reports/item_card.csv", params: dates
      expect(response.body).to match(/Report Flour,.*,bag,0.0,0.00,2.5,75.00,0.0,0.00,2.5,/)
    end
  end

  describe "store units" do
    # 3 on hand from the setup, + 24 = 27: 2 bags of 12 and 3 left over.
    before do
      bag = Unit.find_or_create_by!(name: "bag", company: company)
      flour.ingredient_units.create!(unit: "bag", base_units_per_unit: 12)
      flour.reload.update!(count_unit_id: bag.id) if count_unit
      StockAdjustment.create!(ingredient: flour, user: owner, location: location, quantity_delta: 24,
        adjustment_type: "manual_add", unit_cost_cents: 250)
      flour.ingredient_locations.first.update!(quantity_on_hand: 27)
      StockAdjustment.create!(ingredient: flour, user: owner, location: location, quantity_delta: -15,
        adjustment_type: "consumption", unit_cost_cents: 250)
      take = StockTake.create!(company: company, user: owner, location: location, status: "completed",
        completed_at: Time.current, items_hand_picked: true)
      take.stock_take_items.create!(ingredient: flour, expected_quantity: 27, counted_quantity: 12, variance: -15)
    end

    def figures(report, query)
      get "/admin/inventory/reports/#{report}", params: query
      expect(response).to have_http_status(:ok)
      row = Nokogiri::HTML(response.body).css("tbody tr").find { |tr| tr.text.include?("Report Flour") }
      row.css("td").map { |td| td.text.squish.gsub(/\s/, "") }
    end

    [true, false].each do |with_count_unit|
      context(with_count_unit ? "with a count unit" : "with only a bigger unit") do
        let(:count_unit) { with_count_unit }

        {
          turnover: [dates, "|1bag|"],
          stock_levels: [{ status: "all" }, "|1bag|"],
          adjustments: [dates, "|2bag+3"],
          variance: [dates, "|1bag+3"],
          count_history: [dates, "-(1bag+3"]
        }.each do |report, (query, expected)|
          it "shows #{report} in bags" do
            expect(figures(report, query).join("|")).to include(expected)
          end
        end

        it "shows stagnant items in bags" do
          travel_to(10.days.from_now) do
            expect(figures(:stagnant_items, { days: 1 }).join("|")).to include("|1bag|")
          end
        end
      end
    end
  end

  it "keeps another company's items out" do
    other = create(:company)
    Current.company = other
    stranger = create(:ingredient, company: other, ingredient_category: create(:ingredient_category, company: other),
      name: "Stranger Salt")
    StockAdjustment.create!(ingredient: stranger, user: create(:user, :owner, company: other), quantity_delta: 9,
      adjustment_type: "manual_add", unit_cost_cents: 100)
    Current.company = company

    get "/admin/inventory/reports/item_card", params: dates
    expect(response.body).not_to include("Stranger Salt")
  end
end
