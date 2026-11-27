# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Ingredient adjustments: type filter", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { create(:company) }
  let(:owner) { create(:user, :owner, company: company) }
  let(:category) { create(:ingredient_category, company: company) }
  let(:location) { create(:location, company: company) }
  let(:flour) { create(:ingredient, company: company, ingredient_category: category, name: "Filter Flour") }

  before do
    Current.company = company
    sign_in owner
    flour.ingredient_locations.create!(location: location, quantity_on_hand: 0, reorder_threshold: 5, max_quantity: 10)
    StockAdjustment.create!(ingredient: flour, user: owner, location: location, quantity_delta: 5,
      adjustment_type: "manual_add", unit_cost_cents: 100, reason_notes: "added-row")
    StockAdjustment.create!(ingredient: flour, user: owner, location: location, quantity_delta: -2,
      adjustment_type: "waste_spoilage", unit_cost_cents: 100, reason_notes: "spoiled-row")
  end

  def csv_reasons(params = {})
    get adjustments_admin_inventory_ingredient_path(flour, format: :csv, **params)
    CSV.parse(response.body.delete_prefix("﻿"), headers: true).map { |row| row["Reason"] }
  end

  it "shows every type when no type is picked" do
    expect(csv_reasons).to contain_exactly("added-row", "spoiled-row")
  end

  it "keeps only the picked type" do
    expect(csv_reasons(adjustment_type: "waste_spoilage")).to eq(["spoiled-row"])
  end

  it "ignores an unknown type instead of hiding everything" do
    expect(csv_reasons(adjustment_type: "bogus")).to contain_exactly("added-row", "spoiled-row")
  end

  it "selects the picked type in the dropdown and carries it into the CSV link" do
    get admin_inventory_ingredient_path(flour, tab: "movements", adjustment_type: "waste_spoilage"),
      headers: { "Turbo-Frame" => Admin::Inventory::IngredientsController::TAB_FRAME }

    doc = Nokogiri::HTML(response.body)
    expect(doc.at_css("select[name=adjustment_type] option[selected]")["value"]).to eq("waste_spoilage")
    expect(doc.at_css("a[href*='.csv']")["href"]).to include("adjustment_type=waste_spoilage")
    expect(response.body).not_to include("added-row")
  end
end
