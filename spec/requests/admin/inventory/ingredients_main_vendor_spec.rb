# frozen_string_literal: true

require "rails_helper"

# Items nobody is the main vendor of are on no vendor's purchase request, so the
# ingredients list counts them in its setup issues and can list them.
RSpec.describe "Admin::Inventory::Ingredients without a main vendor", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { create(:company) }
  let(:owner) { create(:user, :owner, company: company) }
  let(:category) { create(:ingredient_category, company: company) }
  let(:first) { Supplier.create!(name: "First Co", company: company) }
  let(:second) { Supplier.create!(name: "Second Co", company: company) }
  let(:closed) { Supplier.create!(name: "Closed Co", company: company, active: false) }

  before do
    Current.company = company
    sign_in owner
    item("Settled", first => true, second => false)
    item("Undecided", first => false, second => false)
    item("Orphan", {})
    item("Closed vendor", closed => true)
    item("Retired", {}).update!(active: false)
  end

  def item(name, links)
    create(:ingredient, company: company, ingredient_category: category, name: name).tap do |ingredient|
      links.each do |supplier, main|
        SupplierIngredient.create!(supplier: supplier, ingredient: ingredient, price_cents: 100, preferred: main)
      end
    end
  end

  def make(ingredient)
    ManufacturingTemplate.new(company: company, name: ingredient.name, output_ingredient: ingredient)
                         .save!(validate: false)
  end

  def listed_names
    Nokogiri::HTML(response.body).css("tbody tr td:nth-child(2) a.font-medium").map { |a| a.text.strip }
  end

  it "counts them in the setup issues and links to the filtered list" do
    get setup_issues_admin_inventory_ingredients_path
    expect(response.body).to include(I18n.t("inventory.ingredients.index.no_main_vendor_count", count: 3))
    expect(response.body).to include("supplier_id=no_main")
  end

  it "lists exactly the counted items, each saying what is missing" do
    get admin_inventory_ingredients_path(supplier_id: "no_main")
    expect(listed_names).to match_array(["Undecided", "Orphan", "Closed vendor"])

    notes = Nokogiri::HTML(response.body).css("[data-role='main-vendor-missing']").map { |n| n.text.squish }
    expect(notes).to match_array([0, 1, 2].map { |n| I18n.t("inventory.ingredients.index.main_vendor_missing", count: n) })
  end

  it "combines with the search and the status filter" do
    get admin_inventory_ingredients_path(supplier_id: "no_main", q: { name_or_code_cont: "Orph", ingredient_category_id_eq: category.id })
    expect(listed_names).to eq(["Orphan"])
    get admin_inventory_ingredients_path(supplier_id: "no_main", status: "inactive")
    expect(listed_names).to eq(["Retired"])
  end

  it "leaves out services and what we manufacture ourselves, unless vendors supply it too" do
    make(item("Home sauce", {}))
    make(item("Mixed sauce", first => false))
    service = item("Delivery", {})
    service.update_column(:item_type, "service")

    expect(Ingredient.active.without_main_vendor.pluck(:name))
      .to match_array(["Undecided", "Orphan", "Closed vendor", "Mixed sauce"])
  end

  it "drops an item once its main vendor is chosen" do
    link = Ingredient.find_by!(name: "Undecided").supplier_ingredients.find_by!(supplier: second)
    link.update!(preferred: true)
    get setup_issues_admin_inventory_ingredients_path
    expect(response.body).to include(I18n.t("inventory.ingredients.index.no_main_vendor_count", count: 2))
  end
end
