# frozen_string_literal: true

require "rails_helper"

# The Batches tab says where each batch came from, read from what batch
# creation already records (nothing new is stored).
RSpec.describe "Ingredient batch source column", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { Current.company }
  let(:owner) { create(:user, :owner, company: company) }
  let(:category) { IngredientCategory.create!(name: "Produce", position: 1, company: company) }
  let(:ingredient) do
    Ingredient.create!(name: "Tomatoes", ingredient_category: category, unit: "kg",
      reorder_threshold: 1, cost_per_unit_cents: 250, quantity_on_hand: 0, company: company)
  end
  let(:kitchen) { create(:location, company: company, name: "Kitchen A") }
  let(:frame) { { "Turbo-Frame" => Admin::Inventory::IngredientsController::TAB_FRAME } }
  let(:transfer) { create(:stock_transfer, company: company, to_location: kitchen) }

  before do
    sign_in owner
    ingredient.ingredient_locations.create!(location: kitchen, quantity_on_hand: 0, reorder_threshold: 0, max_quantity: 0)

    # A manual add: the batch is made first and carries "ADJ-<movement id>".
    StockAdjustment.create!(ingredient: ingredient, user: owner, location: kitchen, quantity_delta: 5,
      adjustment_type: "manual_add", unit_cost_cents: 100, reason_notes: "found", maintain_batches: true)

    # A transfer arrival: its movement row points at the batch.
    arrival = ingredient.stock_batches.create!(location: kitchen, quantity_received: 3, quantity_remaining: 3,
      cost_per_unit_cents: 100, received_on: Date.current, batch_reference: "XFER-x-1")
    StockAdjustment.create!(ingredient: ingredient, user: owner, location: kitchen, quantity_delta: 3,
      adjustment_type: "transfer_in", unit_cost_cents: 100, stock_batch: arrival, stock_transfer: transfer)

    ingredient.stock_batches.create!(location: kitchen, quantity_received: 1, quantity_remaining: 1,
      cost_per_unit_cents: 100, received_on: Date.current, batch_reference: "RESYNC-20261201")
    ingredient.stock_batches.create!(location: kitchen, quantity_received: 2, quantity_remaining: 2,
      cost_per_unit_cents: 100, received_on: Date.current, batch_reference: "OLD-REF-7")
  end

  it "shows the source of each batch, linking documents that have a page" do
    get admin_inventory_ingredient_path(ingredient, tab: "batches"), headers: frame

    expect(response).to have_http_status(:ok)
    body = response.body
    expect(body).to include(I18n.t("inventory.ingredients.batches.source"))
    expect(body).to include(I18n.t("inventory.adjustment_types.manual_add"))
    expect(body).to include(I18n.t("inventory.adjustment_types.transfer_in"))
    expect(body).to include(%(href="#{admin_inventory_stock_transfer_path(transfer)}"))
    expect(body).to include(transfer.transfer_number)
    expect(body).to include(I18n.t("inventory.ingredients.batches.source_resync"))
    expect(body).to include("OLD-REF-7")
  end

  it "names the invoice of an older purchase movement that has no source" do
    supplier = Supplier.create!(name: "Veg Co", company: company)
    invoice = VendorInvoice.new(supplier: supplier, invoice_number: "VI-OLD-1", invoice_date: Date.current, received_on: Date.current, user: owner,
      company: company)
    invoice.save!(validate: false)
    line = invoice.vendor_invoice_lines.new(ingredient: ingredient, quantity: 4, unit_price_cents: 100)
    line.save!(validate: false)
    batch = ingredient.stock_batches.create!(location: kitchen, quantity_received: 4, quantity_remaining: 4,
      cost_per_unit_cents: 100, received_on: Date.current, vendor_invoice_line: line)
    StockAdjustment.create!(ingredient: ingredient, user: owner, location: kitchen, quantity_delta: 4,
      adjustment_type: "vendor_invoice", unit_cost_cents: 100, stock_batch: batch)

    source = Inventory::BatchSources.for([batch]).fetch(batch.id)

    expect(source.kind).to eq("vendor_invoice")
    expect(source.document).to eq(invoice)
  end

  it "adds the source to the CSV" do
    get batches_admin_inventory_ingredient_path(ingredient, format: :csv)

    rows = CSV.parse(response.body.delete_prefix("﻿"), headers: true)
    expect(rows.headers).to include("Source")
    expect(rows.map { |r| r["Source"] }).to include(
      I18n.t("inventory.adjustment_types.manual_add"),
      "#{I18n.t('inventory.adjustment_types.transfer_in')} #{transfer.transfer_number}",
      I18n.t("inventory.ingredients.batches.source_resync"),
      "OLD-REF-7"
    )
  end
end
