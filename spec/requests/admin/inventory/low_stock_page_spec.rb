# frozen_string_literal: true

require "rails_helper"

# The low-stock page splits its rows into three levels that never overlap, so a
# company that never set reorder levels doesn't see every item flagged as out.
RSpec.describe "Low stock page", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { Current.company }
  let(:owner) { create(:user, :owner, company: company) }
  let(:produce) { IngredientCategory.create!(name: "Produce", position: 1, company: company) }
  let(:dry) { IngredientCategory.create!(name: "Dry goods", position: 2, company: company) }

  def item(name, on_hand:, reorder:, category: produce, max: 0)
    Ingredient.create!(name: name, ingredient_category: category, unit: "kg", reorder_threshold: reorder,
      max_quantity: max, cost_per_unit_cents: 100, quantity_on_hand: on_hand, company: company)
  end

  let!(:out_item) { item("Tomatoes", on_hand: 0, reorder: 10) }
  let!(:low_item) { item("Onions", on_hand: 4, reorder: 10, max: 30) }
  let!(:no_level_item) { item("Saffron", on_hand: 0, reorder: 0, category: dry) }
  let!(:fine_item) { item("Rice", on_hand: 50, reorder: 10) }

  before { sign_in owner }

  def names_in_order
    Nokogiri::HTML(response.body).css("table tbody tr td:first-child a").map(&:text)
  end

  it "lists the three levels most urgent first and leaves stocked items out" do
    get low_stock_admin_inventory_ingredients_path
    expect(response).to have_http_status(:ok)
    expect(names_in_order).to eq(%w[Tomatoes Onions Saffron])
  end

  it "filters by level" do
    get low_stock_admin_inventory_ingredients_path(level: "out")
    expect(names_in_order).to eq(%w[Tomatoes])

    get low_stock_admin_inventory_ingredients_path(level: "low")
    expect(names_in_order).to eq(%w[Onions])

    get low_stock_admin_inventory_ingredients_path(level: "no_level")
    expect(names_in_order).to eq(%w[Saffron])
  end

  it "filters by search and category" do
    get low_stock_admin_inventory_ingredients_path(q: { name_or_code_cont: "oni" })
    expect(names_in_order).to eq(%w[Onions])

    get low_stock_admin_inventory_ingredients_path(q: { ingredient_category_id_eq: dry.id })
    expect(names_in_order).to eq(%w[Saffron])
  end

  it "sorts by name" do
    get low_stock_admin_inventory_ingredients_path(sort: "name", dir: "desc")
    expect(names_in_order).to eq(%w[Tomatoes Saffron Onions])
  end

  it "suggests ordering up to max, else twice the reorder level" do
    get low_stock_admin_inventory_ingredients_path(level: "low")
    row = Nokogiri::HTML(response.body).at_css("table tbody tr")
    expect(row.css("td")[4].text.squish).to include("26")

    get low_stock_admin_inventory_ingredients_path(level: "out")
    row = Nokogiri::HTML(response.body).at_css("table tbody tr")
    expect(row.css("td")[4].text.squish).to include("20")
  end
end
