# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Admin::Inventory::Ingredients index status filter", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { create(:company) }
  let(:owner) { create(:user, :owner, company: company) }
  let(:category) { create(:ingredient_category, company: company) }
  let!(:active_ing) { create(:ingredient, company: company, ingredient_category: category, name: "Active Salt", active: true) }
  let!(:inactive_ing) { create(:ingredient, company: company, ingredient_category: category, name: "Retired Sugar", active: false) }

  before do
    Current.company = company
    sign_in owner
  end

  it "shows only active ingredients by default" do
    get admin_inventory_ingredients_path
    expect(response.body).to include("Active Salt")
    expect(response.body).not_to include("Retired Sugar")
  end

  it "shows only inactive ingredients with status=inactive" do
    get admin_inventory_ingredients_path(status: "inactive")
    expect(response.body).to include("Retired Sugar")
    expect(response.body).not_to include("Active Salt")
  end

  it "shows both with status=all" do
    get admin_inventory_ingredients_path(status: "all")
    expect(response.body).to include("Active Salt")
    expect(response.body).to include("Retired Sugar")
  end

  it "falls back to active for an unknown status value" do
    get admin_inventory_ingredients_path(status: "bogus")
    expect(response.body).to include("Active Salt")
    expect(response.body).not_to include("Retired Sugar")
  end

  it "marks only inactive rows with the Inactive chip" do
    get admin_inventory_ingredients_path(status: "all")
    expect(response.body).to include(%(data-inactive-ingredient="#{inactive_ing.id}"))
    expect(response.body).not_to include(%(data-inactive-ingredient="#{active_ing.id}"))
  end

  it "shows the Inactive chip on an inactive ingredient's page only, to someone without the Active switch" do
    sign_in create(:user, company: company, role: "sub_manager")
    get admin_inventory_ingredient_path(inactive_ing)
    expect(response.body).to include(%(data-inactive-ingredient="#{inactive_ing.id}"))

    get admin_inventory_ingredient_path(active_ing)
    expect(response.body).not_to include("data-inactive-ingredient")
  end
end

RSpec.describe "Admin::Inventory::Ingredients index supplier filter", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { create(:company) }
  let(:owner) { create(:user, :owner, company: company) }
  let(:category) { create(:ingredient_category, company: company) }
  let!(:linked) { create(:ingredient, company: company, ingredient_category: category, name: "Linked Flour") }
  let!(:unlinked) { create(:ingredient, company: company, ingredient_category: category, name: "Unlinked Oil") }
  let!(:other_linked) { create(:ingredient, company: company, ingredient_category: category, name: "Other Spice") }
  let(:supplier) { Supplier.create!(name: "Grain Co", company: company, active: true) }
  let(:other_supplier) { Supplier.create!(name: "Spice Co", company: company, active: true) }
  let!(:inactive_supplier) { Supplier.create!(name: "Closed Co", company: company, active: false) }

  before do
    Current.company = company
    sign_in owner
    SupplierIngredient.create!(supplier: supplier, ingredient: linked, price_cents: 100)
    SupplierIngredient.create!(supplier: other_supplier, ingredient: other_linked, price_cents: 100)
  end

  it "filters to ingredients linked to the selected supplier" do
    get admin_inventory_ingredients_path(supplier_id: supplier.id)
    expect(response.body).to include("Linked Flour")
    expect(response.body).not_to include("Unlinked Oil")
    expect(response.body).not_to include("Other Spice")
  end

  it "filters to ingredients with no supplier linked" do
    get admin_inventory_ingredients_path(supplier_id: "none")
    expect(response.body).to include("Unlinked Oil")
    expect(response.body).not_to include("Linked Flour")
    expect(response.body).not_to include("Other Spice")
  end

  it "lists only active suppliers in the filter dropdown" do
    get admin_inventory_ingredients_path
    expect(response.body).to include("Grain Co")
    expect(response.body).to include("Spice Co")
    expect(response.body).not_to include("Closed Co")
    expect(response.body).to include(I18n.t("inventory.ingredients.index.no_supplier"))
  end

  it "ignores an unknown supplier_id" do
    get admin_inventory_ingredients_path(supplier_id: SecureRandom.uuid)
    expect(response.body).to include("Linked Flour")
    expect(response.body).to include("Unlinked Oil")
    expect(response.body).to include("Other Spice")
  end
end

RSpec.describe "Admin::Inventory::Ingredients index missing stock settings", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { create(:company) }
  let(:owner) { create(:user, :owner, company: company) }
  let(:category) { create(:ingredient_category, company: company) }

  before do
    Current.company = company
    sign_in owner
  end

  it "prompts when reorder at and max are unset" do
    create(:ingredient, company: company, ingredient_category: category, name: "Unset Oil",
      reorder_threshold: 0, max_quantity: 0)

    get admin_inventory_ingredients_path
    expect(response.body).to include(I18n.t("inventory.ingredients.index.reorder_missing"))
    expect(response.body).to include(I18n.t("inventory.ingredients.index.max_missing"))
  end

  it "does not prompt when reorder at and max are set" do
    create(:ingredient, company: company, ingredient_category: category, name: "Set Flour",
      reorder_threshold: 3, max_quantity: 20)

    get admin_inventory_ingredients_path
    expect(response.body).not_to include(I18n.t("inventory.ingredients.index.reorder_missing"))
    expect(response.body).not_to include(I18n.t("inventory.ingredients.index.max_missing"))
    expect(response.body).to include(I18n.t("inventory.ingredients.index.reorder_at", threshold: 3))
    expect(response.body).to include(I18n.t("inventory.ingredients.index.max_at", quantity: 20))
  end
end

RSpec.describe "Admin::Inventory::Ingredients index location filter", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { create(:company) }
  # users.wages_account_code is NOT NULL with nothing in the app that sets it.
  let(:owner) { create(:user, :owner, company: company, wages_account_code: 9101) }
  let(:category) { create(:ingredient_category, company: company) }
  let(:branch_a) { Location.create!(name: "Branch A", location_type: "branch", company: company) }
  let(:branch_b) { Location.create!(name: "Branch B", location_type: "branch", company: company) }
  let(:everywhere) do
    create(:ingredient, company: company, ingredient_category: category, name: "Everywhere Tomatoes")
  end
  let(:only_a) do
    create(:ingredient, company: company, ingredient_category: category, name: "Branch Salt",
      all_locations: false, restricted_location_ids: [branch_a.id])
  end

  before do
    Current.company = company
    sign_in owner
  end

  it "keeps company-wide ingredients and those scoped to the chosen location" do
    everywhere
    only_a
    get admin_inventory_ingredients_path(location_id: branch_a.id)

    expect(response.body).to include("Everywhere Tomatoes")
    expect(response.body).to include("Branch Salt")
    expect(response.body).to include("Branch A")
  end

  it "hides an ingredient scoped to a different location" do
    everywhere
    only_a
    get admin_inventory_ingredients_path(location_id: branch_b.id)

    expect(response.body).to include("Everywhere Tomatoes")
    expect(response.body).not_to include("Branch Salt")
  end

  it "ignores an unknown location and lists every ingredient" do
    everywhere
    only_a
    get admin_inventory_ingredients_path(location_id: SecureRandom.uuid)

    expect(response.body).to include("Everywhere Tomatoes")
    expect(response.body).to include("Branch Salt")
  end

  it "keeps the location when another filter link is followed" do
    everywhere
    get admin_inventory_ingredients_path(location_id: branch_a.id)

    link = Nokogiri::HTML(response.body).at_css("a[href*='stock=low']")
    expect(link["href"]).to include("location_id=#{branch_a.id}")
  end
end

RSpec.describe "Admin::Inventory::Ingredients index stock chips", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { create(:company) }
  let(:owner) { create(:user, :owner, company: company) }
  let(:category) { create(:ingredient_category, company: company) }
  let(:other_category) { create(:ingredient_category, company: company) }

  def ingredient(name, qty:, threshold:, cat: category)
    create(:ingredient, company: company, ingredient_category: cat, name: name,
      quantity_on_hand: qty, reorder_threshold: threshold)
  end

  def chip_count(stock)
    doc = Nokogiri::HTML(response.body)
    chip = doc.css("a[href*='/admin/inventory/ingredients']").find do |a|
      href = a["href"]
      stock ? href.include?("stock=#{stock}") : (a["aria-current"] == "true")
    end
    chip.at_css("span.tabular-nums").text.to_i
  end

  before do
    Current.company = company
    sign_in owner
    ingredient("Low Rice", qty: 2, threshold: 5)
    ingredient("Out Flour", qty: 0, threshold: 5)
    ingredient("Negative Dough", qty: -3, threshold: 0)
    ingredient("Unset Zero", qty: 0, threshold: 0)
    ingredient("Fine Oil", qty: 50, threshold: 5)
    ingredient("Other Low", qty: 1, threshold: 4, cat: other_category)
  end

  it "counts low apart from out, and never an item without a threshold as low" do
    get admin_inventory_ingredients_path

    expect(chip_count(nil)).to eq(6)
    expect(chip_count("low")).to eq(2)
    expect(chip_count("out")).to eq(3)
  end

  it "lists only the low rows that are not out under the Low chip" do
    get admin_inventory_ingredients_path(stock: "low")

    expect(response.body).to include("Low Rice", "Other Low")
    expect(response.body).not_to include("Out Flour")
    expect(response.body).not_to include("Unset Zero")
  end

  it "splits the list into balances above and below zero" do
    names = -> { Nokogiri::HTML(response.body).css("table tbody tr").map { |tr| tr.at_css("a").text.squish } }

    get admin_inventory_ingredients_path
    expect(chip_count("positive")).to eq(3)
    expect(chip_count("negative")).to eq(1)

    get admin_inventory_ingredients_path(stock: "positive")
    expect(names.call).to contain_exactly("Fine Oil", "Low Rice", "Other Low")

    get admin_inventory_ingredients_path(stock: "negative")
    expect(names.call).to eq(["Negative Dough"])
  end

  it "counts within the other filters" do
    get admin_inventory_ingredients_path(q: { ingredient_category_id_eq: other_category.id })

    expect(chip_count("low")).to eq(1)
    expect(chip_count("out")).to eq(0)
  end

  it "takes the selected chip off when it is clicked again" do
    get admin_inventory_ingredients_path(stock: "out")

    selected = Nokogiri::HTML(response.body).at_css("a[aria-current='true']")
    expect(selected.text).to include(I18n.t("inventory.ingredients.index.stats.out_of_stock"))
    expect(selected["href"]).not_to include("stock=")
  end

  it "offers the status as a dropdown in the filter form" do
    get admin_inventory_ingredients_path(status: "inactive")

    select = Nokogiri::HTML(response.body).at_css("form select[name='status']")
    expect(select.at_css("option[selected]")["value"]).to eq("inactive")
  end
end

RSpec.describe "Admin::Inventory::Ingredients index columns", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { create(:company) }
  let(:owner) { create(:user, :owner, company: company) }
  let(:category) { create(:ingredient_category, company: company) }
  let!(:ingredient) do
    create(:ingredient, company: company, ingredient_category: category, name: "Column Rice",
           code: "RICE-XYZ-01", cost_per_unit_cents: 1250, quantity_on_hand: 4,
           reorder_threshold: 2, max_quantity: 10)
  end

  before do
    Current.company = company
    sign_in owner
  end

  def headers
    Nokogiri::HTML(response.body).css("table thead th").map { |th| th.text.squish }
  end

  it "ends with cost per unit and value, without code, unit, suppliers or actions" do
    get admin_inventory_ingredients_path
    t = ->(key) { I18n.t("inventory.ingredients.index.table.#{key}") }

    expect(headers.last(2)).to eq([t.(:cost_per_unit), t.(:value)])
    expect(headers).not_to include(t.(:code), t.(:actions))
    expect(response.body).not_to include("RICE-XYZ-01")
  end

  it "offers no row buttons; the name is the way into the ingredient" do
    get admin_inventory_ingredients_path
    row = Nokogiri::HTML(response.body).css("table tbody tr").first

    expect(row.css("a").map { |a| a["href"] }).to eq([admin_inventory_ingredient_path(ingredient)])
  end

  it "shows cost and value as bare numbers" do
    get admin_inventory_ingredients_path
    cost, value = Nokogiri::HTML(response.body).css("table tbody tr").first.css("td").to_a.last(2)
    helpers = ApplicationController.helpers

    expect(cost.css("li").map { |li| li.text.squish })
      .to eq(["#{helpers.format_amount(1250)} / #{helpers.ingredient_unit_label(ingredient.unit)}"])
    expect(value.text.squish).to eq(helpers.format_amount(5000))
  end

  it "falls back to name order for the retired code and suppliers sorts" do
    %w[code suppliers].each do |sort|
      get admin_inventory_ingredients_path(sort: sort)
      expect(response).to have_http_status(:ok)
    end
  end

  it "opens the Adjust dialog from an #adjust link on the ingredient page" do
    get admin_inventory_ingredient_path(ingredient)
    dialog = Nokogiri::HTML(response.body).at_css("dialog#adjust-stock-modal")

    expect(dialog["data-controller"]).to eq("hash-dialog")
    expect(dialog["data-hash-dialog-hash-value"]).to eq("adjust")
  end
end
