# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Ingredient active switch", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { Current.company }
  let(:owner) { create(:user, :owner, company: company) }
  let(:category) { IngredientCategory.create!(name: "Dry", position: 1, company: company) }
  let!(:ingredient) do
    Ingredient.create!(name: "Rice", ingredient_category: category, unit: "kg",
                       reorder_threshold: 1, cost_per_unit_cents: 1_000, quantity_on_hand: 0, company: company)
  end

  before { sign_in owner }

  it "shows the switch on the show page" do
    get admin_inventory_ingredient_path(ingredient)

    expect(response.body).to include(%(data-active-switch="#{ingredient.id}"))
    expect(response.body).to include(%(aria-checked="true"))
  end

  it "deactivates and reactivates without the edit form" do
    patch toggle_active_admin_inventory_ingredient_path(ingredient)
    expect(response).to redirect_to(admin_inventory_ingredient_path(ingredient))
    expect(ingredient.reload).not_to be_active
    expect(flash[:notice]).to include("Rice")

    get admin_inventory_ingredient_path(ingredient)
    expect(response.body).to include(%(aria-checked="false"))

    patch toggle_active_admin_inventory_ingredient_path(ingredient)
    expect(ingredient.reload).to be_active
  end
end
