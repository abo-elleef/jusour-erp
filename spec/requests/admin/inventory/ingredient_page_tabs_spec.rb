# frozen_string_literal: true

require "rails_helper"

# The ingredient page is a shell around one Turbo frame. Overview renders with
# the page; every other tab lazy-loads into the frame from the same URL.
RSpec.describe "Ingredient page tabs", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { Current.company }
  let(:owner) { create(:user, :owner, company: company) }
  let(:category) { IngredientCategory.create!(name: "Produce", position: 1, company: company) }
  let(:ingredient) do
    Ingredient.create!(name: "Tomatoes", ingredient_category: category, unit: "kg",
      reorder_threshold: 1, cost_per_unit_cents: 250, quantity_on_hand: 12, company: company)
  end
  let(:frame) { { "Turbo-Frame" => Admin::Inventory::IngredientsController::TAB_FRAME } }

  before { sign_in owner }

  it "renders the overview inline with the shell, no lazy src" do
    get admin_inventory_ingredient_path(ingredient)

    expect(response).to have_http_status(:ok)
    expect(response.body).to include(I18n.t("inventory.ingredients.show.branch_stock.title"))
    expect(response.body).to include(I18n.t("inventory.ingredients.show.balance_history.title"))
    expect(response.body).not_to include(I18n.t("inventory.ingredients.show.tabs.loading"))
    # Other tabs' content stays out of the first response.
    expect(response.body).not_to include(I18n.t("accounting.audit_history.hint"))
  end

  it "lazy-loads a non-overview tab named in the URL" do
    get admin_inventory_ingredient_path(ingredient, tab: "history")

    expect(response.body).to include(I18n.t("inventory.ingredients.show.tabs.loading"))
    expect(response.body).to match(/<turbo-frame[^>]*id="ingredient_tab"[^>]*src="[^"]*tab=history/)
  end

  Admin::Inventory::IngredientsController::TABS.each do |tab|
    it "renders the #{tab} tab inside the frame without the admin layout" do
      get admin_inventory_ingredient_path(ingredient, tab: tab), headers: frame

      expect(response).to have_http_status(:ok)
      expect(response.body).to include('id="ingredient_tab"')
      expect(response.body).to include(I18n.t("inventory.ingredients.show.tabs.#{tab}"))
      expect(response.body).not_to include("command-palette")
    end
  end

  it "falls back to overview for an unknown tab" do
    get admin_inventory_ingredient_path(ingredient, tab: "nope"), headers: frame

    expect(response.body).to include(I18n.t("inventory.ingredients.show.branch_stock.title"))
  end

  describe "the full movements and batches lists live in their tabs" do
    let(:kitchen) { create(:location, company: company, name: "Kitchen A") }
    let(:branch) { create(:location, company: company, name: "Branch B") }

    before do
      [kitchen, branch].each do |loc|
        ingredient.ingredient_locations.create!(location: loc, quantity_on_hand: 0, reorder_threshold: 0, max_quantity: 0)
      end
      StockAdjustment.create!(ingredient: ingredient, user: owner, location: kitchen, quantity_delta: 5,
        adjustment_type: "manual_add", unit_cost_cents: 100, reason_notes: "kitchen-row")
      StockAdjustment.create!(ingredient: ingredient, user: owner, location: branch, quantity_delta: -2,
        adjustment_type: "waste_spoilage", unit_cost_cents: 100, reason_notes: "branch-row")
    end

    it "redirects the old adjustments page to the Movements tab, keeping its filters" do
      get adjustments_admin_inventory_ingredient_path(ingredient, location_id: kitchen.id, group: "day", junk: "x")

      expect(response).to redirect_to(
        admin_inventory_ingredient_path(ingredient, tab: "movements", location_id: kitchen.id, group: "day")
      )
    end

    it "redirects the old batches page to the Batches tab, keeping its filters" do
      get batches_admin_inventory_ingredient_path(ingredient, show_empty: "1")

      expect(response).to redirect_to(admin_inventory_ingredient_path(ingredient, tab: "batches", show_empty: "1"))
    end

    it "still serves both CSV exports" do
      get adjustments_admin_inventory_ingredient_path(ingredient, format: :csv, location_id: branch.id)
      expect(response.media_type).to eq("text/csv")
      expect(response.body).to include("branch-row")
      expect(response.body).not_to include("kitchen-row")

      get batches_admin_inventory_ingredient_path(ingredient, format: :csv)
      expect(response.media_type).to eq("text/csv")
    end

    it "filters the Movements tab and keeps every link inside the frame" do
      get admin_inventory_ingredient_path(ingredient, tab: "movements", location_id: kitchen.id), headers: frame

      expect(response.body).to include("kitchen-row")
      expect(response.body).not_to include("branch-row")
      doc = Nokogiri::HTML(response.body)
      group_link = doc.css("a").find { |a| a.text.include?(I18n.t("inventory.ingredients.adjustments.group_by_day")) }
      expect(group_link["data-turbo-frame"]).to eq("ingredient_tab")
      expect(group_link["href"]).to include("tab=movements")
    end

    it "shows a bad date as a note instead of failing" do
      get admin_inventory_ingredient_path(ingredient, tab: "movements", start_date: "2026-02-31"), headers: frame

      expect(response).to have_http_status(:ok)
      expect(response.body).to include(I18n.t("inventory.ingredients.adjustments.invalid_dates"))
      expect(response.body).to include("kitchen-row")
    end

    it "pages the Movements tab inside the frame" do
      51.times do |i|
        StockAdjustment.create!(ingredient: ingredient, user: owner, location: kitchen, quantity_delta: 1,
          adjustment_type: "manual_add", unit_cost_cents: 100, reason_notes: "bulk-#{i}")
      end

      get admin_inventory_ingredient_path(ingredient, tab: "movements"), headers: frame

      next_link = Nokogiri::HTML(response.body).css("a").find { |a| a.text.strip == I18n.t("actions.next") }
      expect(next_link["href"]).to include("tab=movements").and include("page=2")
      expect(next_link["data-turbo-frame"]).to eq("ingredient_tab")
    end
  end

  it "sends a recipe add back to the recipes tab" do
    menu_item = create(:menu_item)

    post admin_inventory_ingredient_recipes_path(ingredient),
      params: { recipe: { menu_item_id: menu_item.id, quantity_used: "0.2" } }

    expect(response).to redirect_to(admin_inventory_ingredient_path(ingredient, tab: "recipes"))
  end
end
