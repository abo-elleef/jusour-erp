# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Ingredient cost labelling", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { Current.company }
  let(:owner) { create(:user, :owner, company: company) }
  let(:category) { IngredientCategory.create!(name: "Produce", position: 1, company: company) }
  let!(:ingredient) do
    Ingredient.create!(name: "Tomatoes", ingredient_category: category, unit: "kg",
      reorder_threshold: 1, cost_per_unit_cents: 750, quantity_on_hand: 10, company: company)
  end

  before { sign_in owner }

  # The cost is typed until the first priced receipt, then it follows the
  # running average (Ingredient#cost_locked?, Inventory::RunningAverageCost).
  it "says a typed cost lasts until the first purchase" do
    get admin_inventory_ingredient_path(ingredient)

    expect(response.body).to include(I18n.t("inventory.ingredients.show.cost_hint"))
    expect(response.body).not_to include(I18n.t("inventory.ingredients.show.cost_locked_hint"))
  end

  it "says a locked cost is the running average of purchases" do
    ingredient.update_columns(average_cost_cents: 750)
    CompanySetting.current_or_initialize.update!(ingredient_cost_from_average: true)

    get admin_inventory_ingredient_path(ingredient)

    expect(response.body).to include(I18n.t("inventory.ingredients.show.cost_locked_hint"))
    expect(I18n.t("inventory.ingredients.show.cost_locked_hint", locale: :en)).to match(/average/i)
    expect(I18n.t("inventory.ingredients.show.cost_locked_hint", locale: :ar)).to include("المرجح")
  end

  it "states the real currency on the form rather than dollars" do
    get edit_admin_inventory_ingredient_path(ingredient)

    expect(response.body).to include(ApplicationHelper::MONEY_SYMBOL)
    expect(I18n.t("inventory.ingredients.form.stock_cost_hint", locale: :en, currency: "X", unit: "kg"))
      .not_to match(/dollar/i)
  end
end
