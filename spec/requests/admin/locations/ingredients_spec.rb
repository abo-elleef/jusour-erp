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

  it "splits the list into balances above and below zero at this branch" do
    stock(ingredient("Minus Sauce"), qty: -3)
    stock(ingredient("Elsewhere Minus"), qty: -2, at: other_location)
    names = -> { Nokogiri::HTML(response.body).css("table tbody tr td:nth-child(2) a").map(&:text) }

    get admin_location_ingredients_path(location)
    expect(chip_count("positive")).to eq(2)
    expect(chip_count("negative")).to eq(1)

    get admin_location_ingredients_path(location, stock: "positive")
    expect(names.call).to eq(["Fine Oil", "Low Rice"])

    get admin_location_ingredients_path(location, stock: "negative")
    expect(names.call).to eq(["Minus Sauce"])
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

# The branch list follows the main ingredients list: no code, unit, suppliers
# or action columns, and the cost in every unit then this branch's value last.
RSpec.describe "Admin::Locations::Ingredients columns", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { create(:company) }
  let(:owner) { create(:user, :owner, company: company) }
  let!(:location) { create(:location, company: company) }
  let(:category) { create(:ingredient_category, company: company) }
  let!(:rice) do
    create(:ingredient, company: company, ingredient_category: category, name: "Branch Rice", unit: "kg", code: "RICE-BR-77",
                        cost_per_unit_cents: 1250, quantity_on_hand: 10).tap do |ingredient|
      ingredient.ingredient_units.create!(unit: Unit.create!(name: "sack", company: company), base_units_per_unit: 25, company: company)
    end
  end
  let!(:oil) { create(:ingredient, company: company, ingredient_category: category, name: "Branch Oil", cost_per_unit_cents: 100, quantity_on_hand: 0) }

  before do
    Current.company = company
    sign_in owner
    create(:ingredient_location, location: location, ingredient: rice, quantity_on_hand: 4)
    create(:ingredient_location, location: location, ingredient: oil, quantity_on_hand: -3)
  end

  let(:doc) { Nokogiri::HTML(response.body) }
  let(:helpers) { ApplicationController.helpers }

  def row(name) = doc.css("table tbody tr").find { |tr| tr.text.include?(name) }

  it "ends with cost per unit and value, without code, suppliers or actions" do
    get admin_location_ingredients_path(location)
    headers = doc.css("table thead th").map { |th| th.text.squish }
    t = ->(key) { I18n.t("inventory.ingredients.index.table.#{key}") }

    expect(headers.last(2)).to eq([t.(:cost_per_unit), t.(:value)])
    expect(headers).not_to include(t.(:code), t.(:actions))
    expect(response.body).not_to include("RICE-BR-77")
    expect(doc.css("dialog")).to be_empty
  end

  it "offers no row buttons; the name is the way into the ingredient" do
    get admin_location_ingredients_path(location)

    expect(row("Branch Rice").css("a").map { |a| a["href"] }).to eq([admin_inventory_ingredient_path(rice)])
    expect(row("Branch Rice").css("button")).to be_empty
  end

  it "lists the cost in every unit and values this branch's stock, never below zero" do
    get admin_location_ingredients_path(location)
    rice_cells = row("Branch Rice").css("td").to_a.last(2)

    expect(rice_cells.first.css("li").map { |li| li.text.squish })
      .to eq(["#{helpers.format_amount(31_250)} / sack",
              "#{helpers.format_amount(1250)} / #{helpers.ingredient_unit_label("kg")}"])
    expect(rice_cells.last.text.squish).to eq(helpers.format_amount(5000))
    expect(row("Branch Oil").css("td").last.text.squish).to eq(helpers.format_amount(0))
  end

  it "sorts by this branch's value" do
    get admin_location_ingredients_path(location, sort: "stock_value", dir: "desc")
    names = doc.css("table tbody tr td:nth-child(2) a").map(&:text)

    expect(names.first).to eq("Branch Rice")
  end

  it "falls back to name order for the retired code and suppliers sorts" do
    %w[code suppliers].each do |sort|
      get admin_location_ingredients_path(location, sort: sort)
      expect(response).to have_http_status(:ok)
    end
  end
end
