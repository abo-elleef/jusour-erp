# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Admin::Locations::Ingredients", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { create(:company) }
  let(:owner) { create(:user, :owner, company: company) }

  before do
    Current.company = company
    sign_in owner
  end

  let!(:location) { create(:location, company: company, name: "Westside Branch") }
  let!(:ingredient) { create(:ingredient, company: company, quantity_on_hand: 10.0) }

  describe "GET /admin/locations/:location_id/ingredients" do
    it "shows per-location stock levels" do
      create(:ingredient_location, location: location, ingredient: ingredient, quantity_on_hand: 3.0)

      get admin_location_ingredients_path(location)

      expect(response).to have_http_status(:ok)
    end

    it "filters by low stock" do
      create(:ingredient_location, location: location, ingredient: ingredient,
        quantity_on_hand: 0.5, reorder_threshold: 2.0)

      get admin_location_ingredients_path(location), params: { stock: "low" }

      expect(response).to have_http_status(:ok)
    end
  end

  describe "PATCH /admin/locations/:location_id/ingredients/:id" do
    it "updates the reorder threshold for this location" do
      il = create(:ingredient_location, location: location, ingredient: ingredient, reorder_threshold: 2.0)

      patch admin_location_ingredient_path(location, ingredient), params: {
        ingredient_location: { reorder_threshold: "5.5" }
      }

      expect(il.reload.reorder_threshold.to_f).to eq(5.5)
      expect(response).to redirect_to(admin_location_ingredients_path(location))
    end
  end

  describe "DELETE /admin/locations/:location_id/ingredients/:id" do
    it "removes the ingredient from the location" do
      create(:ingredient_location, location: location, ingredient: ingredient)

      expect {
        delete admin_location_ingredient_path(location, ingredient)
      }.to change(IngredientLocation, :count).by(-1)

      expect(response).to redirect_to(admin_location_ingredients_path(location))
    end
  end

  describe "POST /admin/locations/:location_id/ingredients/:ingredient_id/adjust" do
    # There is no "assign ingredient to location" step any more: the index lists
    # every active ingredient, tracked here or not, so the IngredientLocation row
    # is created on the first write instead. Its defaults still have to come from
    # the ingredient, which is what the old explicit assign action guaranteed.
    it "creates the location row on first adjust, seeded from the ingredient" do
      ingredient.update!(reorder_threshold: 7.0, max_quantity: 40.0)
      expect(IngredientLocation.find_by(location: location, ingredient: ingredient)).to be_nil

      expect {
        post adjust_admin_location_ingredient_path(location, ingredient), params: {
          quantity_delta: "5.0", adjustment_type: "manual_add"
        }
      }.to change(IngredientLocation, :count).by(1)

      il = IngredientLocation.find_by(location: location, ingredient: ingredient)
      expect(il.reorder_threshold).to eq(7.0)
      expect(il.max_quantity).to eq(40.0)
    end

    it "creates a stock adjustment scoped to the location" do
      expect {
        post adjust_admin_location_ingredient_path(location, ingredient), params: {
          quantity_delta: "5.0",
          adjustment_type: "manual_add",
          reason_notes: "Delivery received"
        }
      }.to change(StockAdjustment, :count).by(1)

      adjustment = StockAdjustment.last
      expect(adjustment.location).to eq(location)
      expect(adjustment.quantity_delta).to eq(5.0)
    end

    it "updates the per-location quantity" do
      create(:ingredient_location, location: location, ingredient: ingredient, quantity_on_hand: 3.0)

      post adjust_admin_location_ingredient_path(location, ingredient), params: {
        quantity_delta: "2.0",
        adjustment_type: "manual_add"
      }

      il = IngredientLocation.find_by(location: location, ingredient: ingredient)
      expect(il.quantity_on_hand.to_f).to eq(5.0)
    end

    it "also updates the global ingredient quantity" do
      # The ingredient's stock lives at the location (global = sum of locations).
      create(:ingredient_location, location: location, ingredient: ingredient, quantity_on_hand: 10.0)
      original_qty = ingredient.reload.quantity_on_hand

      post adjust_admin_location_ingredient_path(location, ingredient), params: {
        quantity_delta: "4.0",
        adjustment_type: "delivery"
      }

      expect(ingredient.reload.quantity_on_hand.to_f).to eq(original_qty.to_f + 4.0)
    end
  end
end

RSpec.describe "Admin::Locations::Ingredients stock chips", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { create(:company) }
  let(:owner) { create(:user, :owner, company: company) }
  let(:location) { create(:location, company: company, name: "Westside Branch") }
  let(:other_location) { create(:location, company: company, name: "Eastside Branch") }

  def ingredient(name, active: true)
    create(:ingredient, company: company, name: name, active: active)
  end

  def stock(ingredient, qty:, threshold: 0, at: location)
    create(:ingredient_location, location: at, ingredient: ingredient,
      quantity_on_hand: qty, reorder_threshold: threshold)
  end

  def chip_count(stock)
    doc = Nokogiri::HTML(response.body)
    chip = doc.css("a.rounded-full").find do |a|
      stock ? a["href"].include?("stock=#{stock}") : a["aria-current"] == "true"
    end
    chip.at_css("span.tabular-nums").text.to_i
  end

  before do
    Current.company = company
    sign_in owner

    stock(ingredient("Low Rice"), qty: 2, threshold: 5)
    stock(ingredient("Out Flour"), qty: 0, threshold: 5)
    ingredient("Never Here Salt") # no stock row at this branch: shown as out
    stock(ingredient("Fine Oil"), qty: 50, threshold: 5)
    stock(ingredient("Retired Sugar", active: false), qty: 0, threshold: 5) # not listed
    stock(ingredient("Elsewhere Low"), qty: 1, threshold: 5, at: other_location)
  end

  it "counts exactly the rows each chip lists" do
    get admin_location_ingredients_path(location)

    expect(chip_count(nil)).to eq(5)
    expect(chip_count("low")).to eq(1)
    # Out Flour, Never Here Salt, and Elsewhere Low (nothing at this branch);
    # the inactive Retired Sugar is not listed, so not counted.
    expect(chip_count("out")).to eq(3)

    get admin_location_ingredients_path(location, stock: "out")
    expect(response.body).to include("Out Flour", "Never Here Salt", "Elsewhere Low")
    expect(response.body).not_to include("Retired Sugar")
    expect(response.body).not_to include("Low Rice")
  end

  it "counts within the search" do
    get admin_location_ingredients_path(location, search: "Flour")

    expect(chip_count(nil)).to eq(1)
    expect(chip_count("low")).to eq(0)
    expect(chip_count("out")).to eq(1)
  end

  it "counts and lists batches expiring at this branch only" do
    rice = Ingredient.find_by!(name: "Low Rice")
    oil = Ingredient.find_by!(name: "Fine Oil")
    StockBatch.create!(ingredient: rice, location: location, quantity_received: 2, quantity_remaining: 2,
      cost_per_unit_cents: 100, received_on: Date.current, expires_on: Date.current + 1)
    StockBatch.create!(ingredient: oil, location: other_location, quantity_received: 2, quantity_remaining: 2,
      cost_per_unit_cents: 100, received_on: Date.current, expires_on: Date.current + 1)

    get admin_location_ingredients_path(location, stock: "expiring")

    expect(chip_count(nil)).to eq(1) # the selected chip: Expiring
    expect(response.body).to include("Low Rice")
    expect(response.body).not_to include("Fine Oil")
  end

  it "takes the selected chip off when it is clicked again, keeping the search" do
    get admin_location_ingredients_path(location, stock: "low", search: "Rice")

    selected = Nokogiri::HTML(response.body).at_css("a[aria-current='true']")
    expect(selected["href"]).not_to include("stock=")
    expect(selected["href"]).to include("search=Rice")
  end
end
