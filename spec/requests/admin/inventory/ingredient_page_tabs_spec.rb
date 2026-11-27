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

  it "sends a recipe add back to the recipes tab" do
    menu_item = create(:menu_item)

    post admin_inventory_ingredient_recipes_path(ingredient),
      params: { recipe: { menu_item_id: menu_item.id, quantity_used: "0.2" } }

    expect(response).to redirect_to(admin_inventory_ingredient_path(ingredient, tab: "recipes"))
  end
end
