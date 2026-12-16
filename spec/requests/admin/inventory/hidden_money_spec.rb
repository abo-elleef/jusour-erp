# frozen_string_literal: true

require "rails_helper"

# Without inventory:view_costs / inventory:view_prices no inventory page, tab,
# export or sort may give the figures away. Every figure here is unusual enough
# to be searched for in the raw response.
RSpec.describe "Money hidden from people who may not see it", type: :request do
  include Devise::Test::IntegrationHelpers

  # The product's cost, value and prices, then the average cost (361.38), the
  # count's shortage (3 x 361.38), the order value and the cost of a box of 12.
  COST = /1,?806[.,]90|34,?970[.,]85|1,?084[.,]14|361[.,]38|9,?325[.,]56|777[.,]?13|1,?554[.,]26|3,?108[.,]52|2,?331[.,]39|555[.,]19|222[.,]76|891[.,]04/
  PRICE = /991[.,]37/

  let(:company) { create(:company, business_type: "distribution") }

  # Ahead of the let! record below, which needs the tenant set to resolve its unit.
  before { Current.company = company }

  let(:category) { IngredientCategory.create!(name: "Composites", position: 1, company: company) }
  let(:kitchen) { create(:location, :central_kitchen, company: company) }
  let(:branch) { create(:location, company: company) }
  let(:supplier) { Supplier.create!(name: "Nile", company: company) }
  let(:owner) { create(:user, :owner, company: company) }
  let(:family) { ProductFamily.create!(company: company, name: "Filtek") }
  let!(:product) do
    Ingredient.create!(name: "Filtek", ingredient_category: category, unit: "kg", company: company, product_family: family,
      reorder_threshold: 20, max_quantity: 50, cost_per_unit_cents: 50_000, selling_price_cents: 10_000, quantity_on_hand: 0)
  end

  # Real documents, written by the owner through the app: two kinds of stock
  # movement, an invoice, an open count and edited figures in the history.
  before do
    sign_in owner
    SupplierIngredient.create!(supplier: supplier, ingredient: product, price_cents: 55_519, preferred: true)
    post adjust_admin_inventory_ingredient_path(product), params: {
      location_id: kitchen.id, quantity_delta: "4", unit: "kg", adjustment_type: "manual_add", reason_notes: "in"
    }
    post admin_inventory_vendor_invoices_path, params: { vendor_invoice: {
      supplier_id: supplier.id, location_id: kitchen.id, invoice_date: Date.current, received_on: Date.current,
      vendor_invoice_lines_attributes: { "0" => { ingredient_id: product.id, quantity: 4, line_total_dollars: "891.04" } }
    } }
    Current.company = company
    @invoice = VendorInvoice.order(:created_at).last
    product.reload.update!(cost_per_unit_cents: 77_713, selling_price_cents: 99_137)
    Unit.create!(name: "box", company: company) unless company.units.exists?(name: "box")
    product.ingredient_units.create!(unit: "box", base_units_per_unit: 12)
    finished = StockTake.create!(location: kitchen, user: owner, status: "completed", completed_at: Time.current, business_date: Date.current)
    finished.stock_take_items.create!(ingredient: product, expected_quantity: 8, counted_quantity: 5, counted_unit: "kg", variance: -3)
    StockAdjustment.create!(ingredient: product, user: owner, location: kitchen, quantity_delta: -3, unit_cost_cents: 36_138,
      adjustment_type: "cycle_count_correction", source: finished, created_at: 60.days.ago)
    @take = StockTake.create!(location: kitchen, user: owner, status: "in_progress", business_date: Date.current)
    @take.stock_take_items.create!(ingredient: product, expected_quantity: 8, counted_quantity: 5, counted_unit: "kg", variance: -3)
    sign_out owner
  end

  let(:pages) do
    tabs = Admin::Inventory::IngredientsController::TABS.map { |tab| [admin_inventory_ingredient_path(product, tab: tab), "ingredient_tab"] }
    supplier_tabs = Admin::Inventory::SuppliersController::TABS.map { |tab| [admin_inventory_supplier_path(supplier, tab: tab), "supplier_tab"] }
    reports = %w[movements variance transfer_trends item_card count_history stock_levels stagnant_items].flat_map do |name|
      [public_send("admin_inventory_reports_#{name}_path"), public_send("admin_inventory_reports_#{name}_path", format: :csv)]
    end
    plain = [
      admin_root_path,
      admin_inventory_ingredients_path, admin_inventory_ingredients_path(sort: "stock_value"), admin_inventory_ingredients_path(format: :csv),
      admin_inventory_ingredient_path(product), edit_admin_inventory_ingredient_path(product), new_admin_inventory_ingredient_path,
      low_stock_admin_inventory_ingredients_path, setup_issues_admin_inventory_ingredients_path,
      service_candidates_admin_inventory_ingredients_path, adjustments_admin_inventory_ingredient_path(product, format: :csv),
      batches_admin_inventory_ingredient_path(product, format: :csv), new_admin_inventory_ingredient_consolidation_path(product),
      admin_inventory_product_families_path, admin_inventory_product_family_path(family), admin_inventory_variant_grouping_index_path,
      admin_inventory_ingredient_availabilities_path, admin_inventory_ingredient_categories_path,
      count_sheet_admin_inventory_ingredient_category_path(category),
      admin_inventory_suppliers_path, admin_inventory_suppliers_path(balance: "nonzero", sort: "outstanding"),
      admin_inventory_supplier_path(supplier), purchase_request_admin_inventory_supplier_path(supplier),
      purchase_request_admin_inventory_supplier_path(supplier, format: :csv), count_sheet_admin_inventory_supplier_path(supplier),
      admin_inventory_stock_takes_path, admin_inventory_stock_take_path(@take, sort: "variance_value"), count_sheet_admin_inventory_stock_take_path(@take),
      admin_inventory_stock_transfers_path, new_admin_inventory_stock_transfer_path, admin_inventory_stock_transfer_templates_path,
      new_admin_inventory_stock_transfer_template_path,
      admin_inventory_unit_conversions_path, admin_inventory_unit_conversions_path(format: :csv), admin_inventory_units_setup_index_path(need: "all"),
      admin_inventory_reports_item_card_path(ingredient_id: product.id), admin_inventory_reports_item_card_path(ingredient_id: product.id, format: :csv),
      admin_inventory_reports_stock_levels_path(status: "all"), admin_inventory_reports_stagnant_items_path(days: 1),
      admin_inventory_reports_count_history_path(ingredient_id: product.id, sort: "value"),
      admin_location_ingredients_path(kitchen), admin_location_ingredients_path(kitchen, sort: "stock_value"), admin_location_path(kitchen)
    ]
    (plain + reports).map { |path| [path, nil] } + tabs + supplier_tabs
  end

  let(:money_pages) do
    [admin_inventory_vendor_invoices_path, admin_inventory_vendor_invoice_path(@invoice), new_admin_inventory_vendor_invoice_path,
     admin_inventory_vendor_credit_notes_path, admin_inventory_import_shipments_path, admin_inventory_batch_price_checks_path,
     admin_inventory_running_average_switch_path, statement_admin_inventory_supplier_path(supplier)] +
      %w[valuation vendor_basket vendor_purchases_summary adjustments turnover].map { |name| public_send("admin_inventory_reports_#{name}_path") }
  end

  def user_without(*keys)
    Current.company = company
    role = Role.create!(company: company, name: "Custom #{SecureRandom.hex(3)}",
      permissions: Permission::KEYS.grep(/\Ainventory:|\Adashboard:|\Areports:(inventory|purchases)\z/) - keys)
    create(:user, company: company, role: "custom", role_id: role.id, all_locations: true)
  end

  # Every page must really open: a redirect would pass the scan for nothing.
  def pages_showing(pattern)
    pages.filter_map do |path, frame|
      get path, headers: frame ? { "Turbo-Frame" => frame } : {}
      expect(response).to have_http_status(:ok), "#{path} answered #{response.status}"

      "#{path}: #{response.body[pattern]}" if response.body.match?(pattern)
    end
  end

  it "shows costs on these pages to someone who may see them, so the scan below means something" do
    sign_in user_without
    shown = pages_showing(COST)
    expect(shown.size).to be >= 30
    # One of each kind of page, so a page that stops carrying money is noticed.
    %w[stock_takes/ unit_conversions unit_conversions.csv count_history stock_levels.csv stock_levels? stagnant_items.csv
       item_card.csv tab=history tab=purchases tab=ingredients purchase_request.csv].each do |part|
      expect(shown.join("\n")).to include(part)
    end
    expect(pages_showing(PRICE).size).to be >= 4
    money_pages.each { |path| get path; expect(response).to have_http_status(:ok), path }
  end

  it "never shows a cost without view_costs" do
    sign_in user_without("inventory:view_costs")
    expect(pages_showing(COST)).to eq([])
  end

  it "never shows a selling price without view_prices" do
    sign_in user_without("inventory:view_prices")
    expect(pages_showing(PRICE)).to eq([])
  end

  it "closes the pages that are all about cost, and links to none of them" do
    sign_in user_without("inventory:view_costs")
    money_pages.each do |path|
      get path
      expect(response).to have_http_status(:redirect), "#{path} opened"
    end

    links = money_pages.map { |path| %(href="#{path}) }
    linking = pages.filter_map do |path, frame|
      get path, headers: frame ? { "Turbo-Frame" => frame } : {}
      found = links.select { |link| response.body.include?(link) }
      "#{path}: #{found.join(", ")}" if found.any?
    end
    expect(linking).to eq([])
  end

  it "keeps quantities in an export after taking the money out" do
    sign_in user_without("inventory:view_costs")
    get admin_inventory_reports_stock_levels_path(status: "all", format: :csv)
    rows = CSV.parse(response.body.delete("﻿").force_encoding("UTF-8"))
    expect(rows[1]).to include("On hand", "Order qty", "Order unit")
    expect(rows[1]).not_to include("Order value")
    expect(rows[2][rows[1].index("On hand")].to_d).to eq(5)
    expect(rows[2].size).to eq(rows[1].size)
  end

  it "leaves line costs out of a production template, where the page also carries them for its script" do
    restaurant = create(:company)
    Current.company = restaurant
    flour = create(:ingredient, company: restaurant, cost_per_unit_cents: 77_713)
    dough = create(:ingredient, company: restaurant)
    template = ManufacturingTemplate.create!(company: restaurant, name: "Dough", yield_quantity: 1, active: false,
      output_ingredient: dough, yield_unit: dough.unit)
    template.manufacturing_template_lines.create!(ingredient: flour, quantity_used: 1, unit: flour.unit)

    body_for = lambda do |keys|
      Current.company = restaurant
      role = Role.create!(company: restaurant, name: "Custom #{SecureRandom.hex(3)}", permissions: keys)
      sign_in create(:user, company: restaurant, role: "custom", role_id: role.id, all_locations: true)
      get admin_inventory_manufacturing_template_path(template),
        headers: { "Turbo-Frame" => Admin::Inventory::ManufacturingTemplatesController::TAB_FRAME }
      expect(response).to have_http_status(:ok)
      response.body
    end
    keys = Permission::KEYS.grep(/\Ainventory:/)
    expect(body_for.call(keys)).to match(/777\.13/).and match(/77713/)
    expect(body_for.call(keys - ["inventory:view_costs"])).not_to match(/777\.?13/)
  end
end
