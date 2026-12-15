# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Ingredient service type", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { Current.company }
  let(:owner) { create(:user, :owner, company: company) }
  let(:location) { create(:location, company: company) }
  let(:category) { IngredientCategory.create!(name: "Packing", position: 1, company: company) }
  let(:account) { ExpenseCategory.create!(name: "Packaging design", category_type: "other", position: 1, company: company) }
  let!(:ingredient) do
    Ingredient.create!(name: "Films + design", ingredient_category: category, unit: "pieces",
                       reorder_threshold: 1, cost_per_unit_cents: 1_000, quantity_on_hand: 0, company: company)
  end

  before do
    sign_in owner
    StockAdjustment.create!(ingredient: ingredient, user: owner, location: location, quantity_delta: 2,
                            adjustment_type: "manual_add")
  end

  it "converts a stock item from the edit form, writing off its balance" do
    patch admin_inventory_ingredient_path(ingredient),
          params: { ingredient: { name: "Films + design", item_type: "service", expense_category_id: account.id } }

    expect(response).to redirect_to(admin_inventory_ingredient_path(ingredient))
    ingredient.reload
    expect(ingredient).to be_service
    expect(ingredient.expense_category).to eq(account)
    expect(ingredient.quantity_on_hand).to eq(0)
    expect(ingredient.ingredient_locations).to be_empty
  end

  it "keeps the item as goods when no expense account is chosen" do
    patch admin_inventory_ingredient_path(ingredient),
          params: { ingredient: { name: "Films (renamed)", item_type: "service", expense_category_id: "" } }

    expect(response).to have_http_status(:unprocessable_entity)
    ingredient.reload
    expect(ingredient).to be_stocked
    expect(ingredient.name).to eq("Films + design")
    expect(ingredient.quantity_on_hand).to eq(2)
  end

  it "shows the item on the review page and as a service on the list once converted" do
    get service_candidates_admin_inventory_ingredients_path
    expect(response).to have_http_status(:ok)

    Inventory::ConvertToServiceItem.call!(ingredient: ingredient, user: owner, expense_category: account)
    get admin_inventory_ingredients_path
    expect(response).to have_http_status(:ok)
    expect(response.body).to include(I18n.t("inventory.ingredients.service.badge"))

    get edit_admin_inventory_ingredient_path(ingredient)
    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Packaging design")
  end

  describe "the review page" do
    let(:supplier) { Supplier.create!(name: "Packing Co", lead_time_days: 1, company: company) }

    def bill(item, line_total_cents)
      invoice = VendorInvoice.new(supplier: supplier, user: owner, location: location, company: company,
                                  invoice_date: Date.current, received_on: Date.current)
      invoice.vendor_invoice_lines.build(ingredient: item, quantity: 1, line_total_cents: line_total_cents)
      invoice.save!
    end

    def listed_names
      Nokogiri::HTML(response.body).css("tbody tr td:first-child a").map(&:text)
    end

    let!(:transport) do
      Ingredient.create!(name: "Transport", ingredient_category: category, unit: "pieces",
                         reorder_threshold: 1, cost_per_unit_cents: 1_000, quantity_on_hand: 0, company: company)
    end

    before do
      bill(ingredient, 5_000)
      bill(transport, 90_000)
    end

    it "lists the biggest billed first and sorts by the chosen column" do
      get service_candidates_admin_inventory_ingredients_path
      expect(listed_names).to eq(["Transport", "Films + design"])

      get service_candidates_admin_inventory_ingredients_path(sort: "name", dir: "asc")
      expect(listed_names).to eq(["Films + design", "Transport"])

      get service_candidates_admin_inventory_ingredients_path(sort: "bogus", dir: "bogus")
      expect(listed_names).to eq(["Transport", "Films + design"])
    end

    it "keeps confirmed services on their own tab" do
      Inventory::ConvertToServiceItem.call!(ingredient: ingredient, user: owner, expense_category: account)

      get service_candidates_admin_inventory_ingredients_path
      expect(listed_names).to eq(["Transport"])

      get service_candidates_admin_inventory_ingredients_path(tab: "services")
      expect(response.body).to include("Films + design", "Packaging design")
      expect(response.body).not_to include("Transport")
    end
  end
end
