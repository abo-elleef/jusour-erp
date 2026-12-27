# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Admin::Inventory::Suppliers show ingredient balances", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { create(:company) }
  let(:owner) { create(:user, :owner, company: company) }
  let(:location_a) { create(:location, company: company, name: "Kitchen A") }
  let(:location_b) { create(:location, company: company, name: "Branch B") }
  let(:category) { create(:ingredient_category, company: company) }
  let(:ingredient) do
    create(:ingredient, company: company, ingredient_category: category, name: "Chicken", quantity_on_hand: 0)
  end
  let(:supplier) { Supplier.create!(name: "Meat Co", company: company, lead_time_days: 2) }

  before do
    Current.company = company
    sign_in owner
    SupplierIngredient.create!(
      supplier: supplier,
      ingredient: ingredient,
      price_cents: 1_000,
      preferred: true
    )
    IngredientLocation.create!(ingredient: ingredient, location: location_a, quantity_on_hand: 12, reorder_threshold: 2)
    IngredientLocation.create!(ingredient: ingredient, location: location_b, quantity_on_hand: 3, reorder_threshold: 2)
    ingredient.update_column(:quantity_on_hand, 15)
  end

  it "shows company-wide balance by default" do
    ingredient.update_columns(max_quantity: 20)
    get_supplier_tab(supplier, "ingredients")
    expect(response).to have_http_status(:ok)
    expect(row_numbers).to eq(%w[15 2 20])
    expect(response.body).to include(I18n.t("inventory.suppliers.show.all_locations"))
    expect(response.body).to include(I18n.t("inventory.suppliers.show.max_quantity"))
  end

  it "filters balance to the selected location" do
    IngredientLocation.where(ingredient: ingredient, location: location_a).update_all(max_quantity: 18)
    get_supplier_tab(supplier, "ingredients", location_id: location_a.id)
    expect(response).to have_http_status(:ok)
    expect(response.body).to include(I18n.t("inventory.suppliers.show.ingredients_hint_location", location: location_a.name))
    expect(row_numbers).to eq(%w[12 2 18])
  end

  it "freezes the column titles on the page scroll, without a scrolling box" do
    get_supplier_tab(supplier, "ingredients")
    table = Nokogiri::HTML(response.body).at_css("table.freeze-table")
    expect(table).to be_present
    boxes = table.ancestors.filter_map { |node| node["class"] if node.element? }.join(" ")
    expect(boxes).not_to match(/overflow-(auto|hidden|x-auto|y-auto)|max-h-/)
  end

  it "has no preferred column" do
    get_supplier_tab(supplier, "ingredients", sort: "preferred")
    expect(response).to have_http_status(:ok)
    expect(response.body).not_to include("sort=preferred")
    expect(Nokogiri::HTML(response.body).css("thead th").size).to eq(7)
  end

  it "lists only the ingredients this supplier is the main vendor of" do
    other = Supplier.create!(name: "Second Co", company: company, lead_time_days: 2)
    SupplierIngredient.create!(supplier: other, ingredient: ingredient, price_cents: 900)

    get_supplier_tab(supplier, "ingredients")
    expect(response.body).to include("Chicken")
    get_supplier_tab(other, "ingredients")
    expect(response.body).not_to include("Chicken")
    expect(response.body).to include(ERB::Util.html_escape(I18n.t("inventory.suppliers.show.ingredients_empty")))
  end

  it "sorts ingredients by name and preserves the location filter" do
    beef = create(:ingredient, company: company, ingredient_category: category, name: "Beef", quantity_on_hand: 1)
    SupplierIngredient.create!(supplier: supplier, ingredient: beef, price_cents: 500, preferred: true)
    IngredientLocation.create!(ingredient: beef, location: location_a, quantity_on_hand: 1, reorder_threshold: 1)

    get_supplier_tab(supplier, "ingredients", location_id: location_a.id, sort: "ingredient", dir: "asc")
    expect(response).to have_http_status(:ok)
    expect(response.body).to include("sort=ingredient")
    expect(response.body).to include("location_id=#{location_a.id}")
    expect(order_of(%w[Beef Chicken])).to eq(%w[Beef Chicken])

    get_supplier_tab(supplier, "ingredients", location_id: location_a.id, sort: "ingredient", dir: "desc")
    expect(order_of(%w[Beef Chicken])).to eq(%w[Chicken Beef])
  end

  it "shows stock in the counting unit and the ingredient's own cost in every unit" do
    box = Unit.create!(name: "Box", company: company)
    ingredient.ingredient_units.create!(unit: box, base_units_per_unit: 10, company: company)
    ingredient.update!(count_unit: "Box", reorder_threshold: 20, max_quantity: 40)
    ingredient.update_column(:cost_per_unit_cents, 700) # the supplier link says 1,000

    get_supplier_tab(supplier, "ingredients")

    cells = Nokogiri::HTML(response.body).css("tbody tr td")
    expect(cells[2].text.delete(" \n")).to eq("1Box+5#{helper_unit_label(ingredient.unit).delete(' ')}")
    expect(cells[3].text.delete(" \n")).to eq("2Box")
    expect(cells[4].text.delete(" \n")).to eq("4Box")
    # 7.00 per base unit × 10 per box, biggest unit first.
    expect(cells[6].css("li").map { |li| li.text.squish })
      .to eq(["70.00 / Box", "7.00 / #{helper_unit_label(ingredient.unit)}"])
  end

  describe "the unit switch" do
    before do
      box = Unit.create!(name: "Box", company: company)
      ingredient.ingredient_units.create!(unit: box, base_units_per_unit: 10, company: company)
      ingredient.update!(count_unit: "Box", reorder_threshold: 20, max_quantity: 40)
      ingredient.update_column(:cost_per_unit_cents, 8.83)
    end

    it "opens in the count unit" do
      get_supplier_tab(supplier, "ingredients")
      expect(current_units).to eq("units-count")
    end

    it "shows every quantity and the cost in the base unit only" do
      get_supplier_tab(supplier, "ingredients", units: "base")

      unit = helper_unit_label(ingredient.unit)
      cells = Nokogiri::HTML(response.body).css("tbody tr td")
      expect(current_units).to eq("units-base")
      expect(cells[2..4].map { |td| td.text.delete(" \n") }).to eq(%w[15 20 40].map { |n| "#{n}#{unit.delete(' ')}" })
      expect(cells[6].text.squish).to eq("0.0883 / #{unit}")
    end

    it "remembers the choice on another supplier and after a location change" do
      other = Supplier.create!(name: "Second Co", company: company, lead_time_days: 2)
      get_supplier_tab(supplier, "ingredients", units: "base")

      get_supplier_tab(other, "ingredients")
      expect(current_units).to eq("units-base")
      get_supplier_tab(supplier, "ingredients", location_id: location_a.id)
      expect(current_units).to eq("units-base")
      expect(row_numbers.first).to eq("12")

      get_supplier_tab(supplier, "ingredients", units: "count")
      get_supplier_tab(supplier, "ingredients")
      expect(current_units).to eq("units-count")
    end

    it "keeps the location and sort in its links, and is not prefetched" do
      get_supplier_tab(supplier, "ingredients", location_id: location_a.id, sort: "balance", dir: "desc")
      link = Nokogiri::HTML(response.body).at_css("[data-testid='units-base']")
      expect(link["href"]).to include("location_id=#{location_a.id}", "sort=balance", "dir=desc", "units=base")
      expect(link["data-turbo-prefetch"]).to eq("false")
    end

    it "ignores an unknown choice" do
      get_supplier_tab(supplier, "ingredients", units: "nonsense")
      expect(current_units).to eq("units-count")
    end

    it "sorts the cost by the unit shown" do
      # 0.50 a piece beats 0.0883, but a box of ten at 0.0883 (0.883) beats 0.50.
      beef = create(:ingredient, company: company, ingredient_category: category, name: "Beef")
      beef.update_column(:cost_per_unit_cents, 50)
      SupplierIngredient.create!(supplier: supplier, ingredient: beef, price_cents: 500, preferred: true)

      get_supplier_tab(supplier, "ingredients", units: "count", sort: "unit_price", dir: "asc")
      expect(order_of(%w[Beef Chicken])).to eq(%w[Beef Chicken])
      get_supplier_tab(supplier, "ingredients", units: "base", sort: "unit_price", dir: "asc")
      expect(order_of(%w[Beef Chicken])).to eq(%w[Chicken Beef])
    end

    def current_units
      Nokogiri::HTML(response.body).at_css("[data-testid='stock-unit-switch'] [aria-current='true']")["data-testid"]
    end
  end

  # Balance, reorder-at and max as numbers (units are in separate chips).
  def row_numbers
    Nokogiri::HTML(response.body).css("tbody tr").first.css("td")[2..4]
      .map { |td| td.css("span.tabular-nums").map(&:text).join(" ") }
  end

  def helper_unit_label(unit)
    ApplicationController.helpers.ingredient_unit_label(unit)
  end

  def order_of(names)
    body = response.body
    names.sort_by { |n| body.index(">#{n}<") || body.index(n) || Float::INFINITY }
  end
end
