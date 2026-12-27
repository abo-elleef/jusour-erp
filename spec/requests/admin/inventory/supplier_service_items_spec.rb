# frozen_string_literal: true

require "rails_helper"

# A service (delivery, design) is billed by a vendor but never held in stock.
RSpec.describe "Service items on the supplier page", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { Current.company }
  let(:owner) { create(:user, :owner, company: company) }
  let(:location) { create(:location, company: company, name: "Store") }
  let(:category) { create(:ingredient_category, company: company) }
  let(:account) { ExpenseCategory.create!(name: "Delivery costs", category_type: "other", position: 1, company: company) }
  let(:supplier) { Supplier.create!(name: "Packing Co", company: company, lead_time_days: 2) }
  let!(:box) { create(:ingredient, company: company, ingredient_category: category, name: "Box", cost_per_unit_cents: 200) }
  let!(:empty_bag) { create(:ingredient, company: company, ingredient_category: category, name: "Empty bag") }
  let!(:service) do
    create(:ingredient, company: company, ingredient_category: category, name: "A delivery", quantity_on_hand: 0,
                        reorder_threshold: 0, max_quantity: 0, cost_per_unit_cents: 92_500,
                        item_type: "service", expense_category: account)
  end

  before do
    sign_in owner
    [box, empty_bag, service].each do |ingredient|
      SupplierIngredient.create!(supplier: supplier, ingredient: ingredient, price_cents: 100, preferred: true)
    end
    IngredientLocation.create!(ingredient: box, location: location, quantity_on_hand: 12, reorder_threshold: 2, max_quantity: 20)
    IngredientLocation.create!(ingredient: empty_bag, location: location, quantity_on_hand: 0, reorder_threshold: 2, max_quantity: 20)
  end

  [true, false].each do |at_location|
    it "shows a service badge and no stock figures #{at_location ? 'at one location' : 'company-wide'}" do
      get_supplier_tab(supplier, "ingredients", **(at_location ? { location_id: location.id } : {}))

      row = row_for("A delivery")
      expect(row.text).to include(I18n.t("inventory.ingredients.service.badge"))
      expect(row.text).not_to include(I18n.t("inventory.ingredients.index.stats.out_of_stock"))
      expect(row["class"]).not_to include("bg-red-50")
      expect(row.css("td")[2..4].map { |td| td.text.strip }).to all(eq(I18n.t("accounting.shared.em_dash")))
      expect(row.css("td")[6].text).to include("925.00")
      expect(row.css("td").size).to eq(row_for("Box").css("td").size)
    end
  end

  it "does not count a service as something to reorder" do
    get_supplier_tab(supplier, "ingredients", location_id: location.id)
    expect(response.body).to include(I18n.t("inventory.suppliers.show.reorder_count", count: 1))
    get_supplier_tab(supplier, "overview")
    expect(response.body).not_to include("A delivery")
  end

  it "lists services last by default and in stock sorts, whichever way" do
    [{}, { sort: "balance", dir: "asc" }, { sort: "balance", dir: "desc" }, { sort: "max_quantity", dir: "desc" }].each do |params|
      get_supplier_tab(supplier, "ingredients", location_id: location.id, **params)
      expect(names.last).to eq("A delivery"), "with #{params}"
    end
    get_supplier_tab(supplier, "ingredients", sort: "ingredient", dir: "asc")
    expect(names.first).to eq("A delivery")
  end

  it "leaves services off the purchase request, even with an old maximum on them" do
    service.update_columns(max_quantity: 5)
    lines = Inventory::SupplierPurchaseRequestService.new(supplier: supplier, location: location).call
    expect(lines.map { |line| line.ingredient.name }).to eq(["Box", "Empty bag"])
  end

  describe "the main ingredients list" do
    it "sorts services last by stock and status, whichever way" do
      %w[quantity_on_hand status].product(%w[asc desc]).each do |sort, dir|
        get admin_inventory_ingredients_path(sort: sort, dir: dir)
        body = response.body
        expect(body.rindex(">A delivery<")).to be > [body.rindex(">Box<"), body.rindex(">Empty bag<")].max
      end
    end

    it "exports a service with blank stock figures" do
      get admin_inventory_ingredients_path(format: :csv)
      rows = CSV.parse(response.body.force_encoding("UTF-8").delete_prefix("\uFEFF"), headers: true)
      row = rows.find { |r| r["Name"] == "A delivery" }
      expect(row.to_h.values_at("Store", "Total on-hand", "Reorder threshold", "Status")).to eq([nil, nil, nil, "Service"])
      expect(rows.find { |r| r["Name"] == "Box" }["Store"].to_d).to eq(12)
    end
  end

  def rows
    Nokogiri::HTML(response.body).css("tbody tr")
  end

  def names
    rows.map { |tr| tr.at_css("a").text.strip }
  end

  def row_for(name)
    rows.find { |tr| tr.at_css("a").text.strip == name }
  end
end
