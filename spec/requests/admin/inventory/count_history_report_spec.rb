# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Admin::Inventory count history report", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { create(:company) }
  let(:owner) { create(:user, :owner, company: company, name: "Mona") }
  let(:category) { create(:ingredient_category, company: company) }
  let(:branch) { create(:location, :branch, company: company, name: "Downtown") }
  let(:other_branch) { create(:location, :branch, company: company, name: "Mall") }
  let(:buns) { create(:ingredient, company: company, ingredient_category: category, name: "Buns") }
  let(:cheese) { create(:ingredient, company: company, ingredient_category: category, name: "Cheese") }
  let(:range) { { start_date: "2026-11-20", end_date: "2026-11-22" } }

  before do
    Current.company = company
    sign_in owner
  end

  # A completed one-line take, plus the correction row it wrote (as the job does).
  def count!(ingredient, location, expected:, counted:, day:, reason: nil, note: nil, cost: 100)
    take = StockTake.create!(user: owner, location: location, status: "completed", items_hand_picked: true,
                             business_date: day, completed_at: Time.zone.local(day.year, day.month, day.day + 1, 1, 30))
    item = take.stock_take_items.create!(ingredient: ingredient, expected_quantity: expected, counted_quantity: counted,
                                         variance: counted - expected, reason: reason, note: note)
    unless item.variance.zero?
      StockAdjustment.create!(ingredient: ingredient, user: owner, location: location, quantity_delta: item.variance,
                              adjustment_type: "cycle_count_correction", unit_cost_cents: cost, source: take)
    end
    item
  end

  def doc = Nokogiri::HTML(response.body)
  def rows = doc.css("[data-testid=count-history-row]").map { |tr| tr.css("td").map { |td| td.text.squish } }

  it "lists one item's counts at one branch by business day, matches included" do
    count!(buns, branch, expected: 50, counted: 48, day: Date.new(2026, 11, 20), reason: "waste_not_logged", note: "2 dropped")
    count!(buns, branch, expected: 30, counted: 30, day: Date.new(2026, 11, 21))
    count!(buns, other_branch, expected: 9, counted: 8, day: Date.new(2026, 11, 21), reason: "unknown")
    count!(cheese, branch, expected: 5, counted: 6, day: Date.new(2026, 11, 21), reason: "miscount")
    count!(buns, branch, expected: 1, counted: 0, day: Date.new(2026, 11, 25), reason: "unknown") # outside the dates

    get admin_inventory_reports_count_history_path(range.merge(ingredient_id: buns.id, location_id: branch.id))
    expect(response).to have_http_status(:ok)
    expect(rows.size).to eq(2)
    newest, oldest = rows
    expect(newest[0]).to include(I18n.l(Date.new(2026, 11, 21), locale: :ar))
    kg = I18n.t("inventory.unit_labels.kg")
    expect(newest.values_at(2, 4, 5)).to eq(["30#{kg}", "0#{kg}", "0.00"])
    expect(newest[3]).to start_with("30")
    expect(oldest.values_at(2, 4, 5)).to eq(["50#{kg}", "-2#{kg}", "\u2066-2.00\u2069"])
    expect(oldest[3]).to start_with("48")
    expect(oldest[6]).to include(I18n.t("inventory.stock_takes.reasons.waste_not_logged", locale: :ar), "2 dropped")
    expect(oldest[7]).to eq("Mona")

    stats = doc.at("[data-testid=count-history-stats]").text.squish
    expect(stats).to include("2.00") # shortage value
  end

  it "filters by result and by reason, and shows every branch when none is picked" do
    count!(buns, branch, expected: 50, counted: 48, day: Date.new(2026, 11, 20), reason: "theft_missing")
    count!(buns, branch, expected: 30, counted: 30, day: Date.new(2026, 11, 21))
    legacy = count!(buns, other_branch, expected: 9, counted: 8, day: Date.new(2026, 11, 21))

    get admin_inventory_reports_count_history_path(range)
    expect(rows.size).to eq(3)
    expect(doc.at("[data-testid=count-history] thead").text).to include(I18n.t("inventory.reports.shared.location", locale: :ar))

    get admin_inventory_reports_count_history_path(range.merge(result: "match"))
    expect(rows.size).to eq(1)

    get admin_inventory_reports_count_history_path(range.merge(result: "differ"))
    expect(rows.size).to eq(2)

    get admin_inventory_reports_count_history_path(range.merge(reason: "theft_missing"))
    expect(rows.size).to eq(1)

    get admin_inventory_reports_count_history_path(range.merge(reason: "none"))
    expect(rows.size).to eq(1)
    expect(rows.first).to include("Mall")
    expect(legacy.reason).to be_nil
  end

  it "sorts by value, biggest loss first" do
    count!(buns, branch, expected: 10, counted: 9, day: Date.new(2026, 11, 20), reason: "unknown")
    count!(cheese, branch, expected: 10, counted: 5, day: Date.new(2026, 11, 21), reason: "unknown")

    get admin_inventory_reports_count_history_path(range.merge(sort: "value", dir: "asc"))
    expect(rows.map { |r| r[1] }).to eq(%w[Cheese Buns])
  end

  it "reads an older take without a business day on the day it was completed" do
    take = StockTake.create!(user: owner, location: branch, status: "completed", completed_at: Time.zone.local(2026, 11, 21, 14))
    take.stock_take_items.create!(ingredient: buns, expected_quantity: 3, counted_quantity: 3, variance: 0)

    get admin_inventory_reports_count_history_path(range)
    expect(rows.size).to eq(1)
  end

  it "leaves out open, cancelled and uncounted lines, and other companies" do
    open_take = StockTake.create!(user: owner, location: branch, status: "in_progress", business_date: Date.new(2026, 11, 21))
    open_take.stock_take_items.create!(ingredient: buns, expected_quantity: 3, counted_quantity: 2, variance: -1)
    done = StockTake.create!(user: owner, location: branch, status: "completed", business_date: Date.new(2026, 11, 21))
    done.stock_take_items.create!(ingredient: buns, expected_quantity: 3) # not counted

    other = create(:company)
    Current.company = other
    stranger = create(:user, :owner, company: other)
    far = StockTake.create!(user: stranger, location: create(:location, :branch, company: other), status: "completed",
                            business_date: Date.new(2026, 11, 21))
    far.stock_take_items.create!(ingredient: create(:ingredient, company: other, name: "Stranger Salt"),
                                 expected_quantity: 1, counted_quantity: 1, variance: 0)
    Current.company = company

    get admin_inventory_reports_count_history_path(range)
    expect(rows).to be_empty
  end

  it "exports CSV with expected, counted, difference and reason" do
    count!(buns, branch, expected: 50, counted: 48, day: Date.new(2026, 11, 20), reason: "damaged_expired", note: "wet")

    get admin_inventory_reports_count_history_path(range.merge(format: :csv))
    csv = CSV.parse(response.body.delete_prefix("﻿"))
    expect(csv[1]).to include("Business day", "System", "Counted", "Difference", "Reason")
    expect(csv[2]).to include("2026-11-20", "Downtown", "Buns", "50.0", "48.0", "-2.0", "-2.00", "wet", "Mona")
  end

  it "is linked from the usage report's Count now box" do
    create(:ingredient_location, ingredient: buns, location: branch, quantity_on_hand: 4)
    get admin_accounting_ingredient_usage_reports_path(range.merge(ingredient_id: buns.id, location_id: branch.id))
    link = doc.at("[data-testid=count-history-link]")
    expect(link["href"]).to eq(admin_inventory_reports_count_history_path(
      ingredient_id: buns.id, location_id: branch.id, start_date: Date.new(2026, 11, 20), end_date: Date.new(2026, 11, 22)
    ))
  end
end
