# frozen_string_literal: true

require "rails_helper"

# Inventory show pages carry the way back to their list as a breadcrumb at the
# start of the title line (admin/_title_crumbs), like the menu item page.
RSpec.describe "Inventory show page title crumbs", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { create(:company) }
  let(:owner) { create(:user, :owner, company: company) }
  let(:kitchen) { create(:location, :central_kitchen, company: company, name: "Central Kitchen") }
  let(:branch) { create(:location, company: company, name: "Branch A") }
  let(:supplier) { Supplier.create!(name: "Fresh Farms", company: company) }

  before do
    Current.company = company
    sign_in owner
  end

  def expect_crumb(list_path, label_key)
    expect(response).to have_http_status(:ok)
    h1 = response.body[%r{<h1.*?</h1>}m]
    expect(h1).to include(%(href="#{list_path}"))
    expect(h1).to include(I18n.t(label_key))
  end

  it "links a vendor invoice back to the invoice list" do
    invoice = VendorInvoice.create!(
      supplier: supplier, user: owner, location: branch,
      invoice_date: Date.new(2026, 6, 1), received_on: Date.new(2026, 6, 1), company: company
    )

    get admin_inventory_vendor_invoice_path(invoice)

    expect_crumb(admin_inventory_vendor_invoices_path, "inventory.tools.vendor_invoices")
  end

  it "links a stock transfer back to the transfer list" do
    transfer = create(:stock_transfer, company: company, from_location: kitchen, to_location: branch,
      requested_by: owner, transferred_on: Date.current)

    get admin_inventory_stock_transfer_path(transfer)

    expect_crumb(admin_inventory_stock_transfers_path, "inventory.tools.stock_transfers")
  end

  it "links a supplier back to the supplier list" do
    get admin_inventory_supplier_path(supplier)

    expect_crumb(admin_inventory_suppliers_path, "inventory.tools.suppliers")
  end

  it "links a supplier's edit page to the list and to the supplier" do
    get edit_admin_inventory_supplier_path(supplier)

    expect_crumb(admin_inventory_suppliers_path, "inventory.tools.suppliers")
    expect(response.body[%r{<h1.*?</h1>}m]).to include(%(href="#{admin_inventory_supplier_path(supplier)}"))
  end

  it "links a stock transfer's edit page to the list and to the transfer" do
    transfer = create(:stock_transfer, company: company, from_location: kitchen, to_location: branch,
      requested_by: owner, transferred_on: Date.current)

    get edit_admin_inventory_stock_transfer_path(transfer)

    expect_crumb(admin_inventory_stock_transfers_path, "inventory.tools.stock_transfers")
    expect(response.body[%r{<h1.*?</h1>}m]).to include(%(href="#{admin_inventory_stock_transfer_path(transfer)}"))
  end

  {
    "ingredients" => [:new_admin_inventory_ingredient_path, :admin_inventory_ingredients_path, "inventory.tools.ingredients"],
    "low stock" => [:low_stock_admin_inventory_ingredients_path, :admin_inventory_ingredients_path, "inventory.tools.ingredients"],
    "suppliers" => [:new_admin_inventory_supplier_path, :admin_inventory_suppliers_path, "inventory.tools.suppliers"],
    "ingredient categories" => [:new_admin_inventory_ingredient_category_path, :admin_inventory_ingredient_categories_path, "inventory.tools.ingredient_categories"],
    "vendor invoices" => [:new_admin_inventory_vendor_invoice_path, :admin_inventory_vendor_invoices_path, "inventory.tools.vendor_invoices"],
    "stock transfers" => [:new_admin_inventory_stock_transfer_path, :admin_inventory_stock_transfers_path, "inventory.tools.stock_transfers"],
    "transfer templates" => [:new_admin_inventory_stock_transfer_template_path, :admin_inventory_stock_transfer_templates_path, "inventory.tools.stock_transfer_templates"],
    "manufacturing templates" => [:new_admin_inventory_manufacturing_template_path, :admin_inventory_manufacturing_templates_path, "inventory.manufacturing.templates.title"]
  }.each do |name, (page, list, label)|
    it "links the #{name} form page back to its list" do
      get public_send(page)

      expect_crumb(public_send(list), label)
    end
  end
end
