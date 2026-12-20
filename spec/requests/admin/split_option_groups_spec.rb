# frozen_string_literal: true

require "rails_helper"

# Setting up a split group: the group is flagged on its own form, each menu
# item sets how many pieces it splits where the group is attached, and the
# item's Recipe tab shows the options per piece.
RSpec.describe "Admin split option groups", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { Current.company }
  let(:owner) { create(:user, :owner, company: company, wages_account_code: 2501) }
  let(:category) { create(:category, company: company) }
  let(:meal) { create(:menu_item, company: company, name: "Family 12", category: category) }
  let(:hot_piece) { create(:ingredient, company: company, name: "Hot piece", unit: "pieces", cost_per_unit_cents: 1_000) }
  let(:spice) { ModifierGroup.create!(company: company, name: "Hot or cold", split: true) }
  let!(:hot) { spice.modifiers.create!(company: company, name: "Hot") }

  before { sign_in owner }

  it "flags a group as split from its form" do
    post admin_modifier_groups_path, params: { modifier_group: { name: "Spice", split: "1" } }
    expect(ModifierGroup.find_by!(name: "Spice")).to be_split
  end

  it "saves each item's piece count for a split group" do
    patch admin_menu_item_path(meal), params: {
      menu_item: { name: meal.name, modifier_group_ids: [spice.id], split_counts: { spice.id => "12" } }
    }
    expect(meal.menu_item_modifier_groups.find_by!(modifier_group: spice).split_count).to eq(12)
  end

  it "refuses a split group without a count instead of half-saving" do
    patch admin_menu_item_path(meal), params: {
      menu_item: { name: "Renamed", modifier_group_ids: [spice.id], split_counts: { spice.id => "" } }
    }
    expect(response).to have_http_status(:unprocessable_entity)
    expect(response.body).to include(spice.name)
    expect(meal.reload.name).to eq("Family 12")
    expect(meal.menu_item_modifier_groups).to be_empty
  end

  it "shows a split group per piece on the Recipe tab" do
    ModifierRecipe.create!(modifier: hot, ingredient: hot_piece, quantity: 1, unit: "pieces")
    MenuItemModifierGroup.create!(menu_item: meal, modifier_group: spice, position: 0, split_count: 12)

    get admin_menu_item_path(meal, tab: "recipe"), headers: { "Turbo-Frame" => Admin::MenuItemsController::TAB_FRAME }
    body = Nokogiri::HTML(response.body).text.squish
    expect(body).to include(I18n.t("admin.menu_items.show.option_effects.split", count: 12))
    expect(body).to include(I18n.t("admin.menu_items.show.option_effects.per_piece"))
    # All 12 pieces hot: 12 × 10.00 on top of an empty base recipe.
    expect(body).to include("120.00")
    piece_cost = Nokogiri::HTML(response.body).at_css("[data-option-piece-cost]").text.squish
    expect(piece_cost).to eq(I18n.t("admin.menu_items.show.option_effects.piece_cost_html", amount: "10.00"))
    # The pieces and their sum are spelled out under the total.
    expect(body).to include("12 × 10.00 = +120.00")
  end

  it "prices a split option per piece on the Recipe tab" do
    meal.update!(base_price_cents: 20_000)
    hot.update!(price_adjustment_cents: 500)
    ModifierRecipe.create!(modifier: hot, ingredient: hot_piece, quantity: 1, unit: "pieces")
    MenuItemModifierGroup.create!(menu_item: meal, modifier_group: spice, position: 0, split_count: 12)

    get admin_menu_item_path(meal, tab: "recipe"), headers: { "Turbo-Frame" => Admin::MenuItemsController::TAB_FRAME }
    doc = Nokogiri::HTML(response.body)
    # 200.00 + 12 × 5.00 = 260.00; cost 120.00 → 46.2%.
    expect(doc.at_css("[data-option-price]").text.strip).to eq("260.00")
    expect(doc.at_css("[data-option-food-cost-pct]").text.strip).to eq("46.2%")
    expect(doc.at_css("[data-option-piece-price]").text.squish).to include("+5.00")
  end
end
