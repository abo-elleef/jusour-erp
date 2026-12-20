# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Recipe line edits reach every recipe of the item that has the same line", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { Current.company }
  let(:owner) { create(:user, :owner, company: company, wages_account_code: 2501) }
  let!(:turkey) { create(:ingredient, company: company, name: "Turkey", unit: "pieces", cost_per_unit_cents: 750) }
  let!(:strip) { create(:ingredient, company: company, name: "Strip", unit: "pieces", cost_per_unit_cents: 1_000) }
  let!(:sandwich) { create(:menu_item, company: company, name: "Ranchy", base_price_cents: 10_000) }
  let!(:other) { create(:menu_item, company: company, name: "Other", base_price_cents: 10_000) }
  let!(:size) { ModifierGroup.create!(company: company, name: "Size", required: true) }
  let!(:single) { size.modifiers.create!(company: company, name: "Single", position: 0) }
  let!(:large) { size.modifiers.create!(company: company, name: "Large", position: 1) }
  let!(:item_turkey) { Recipe.create!(menu_item: sandwich, ingredient: turkey, quantity_used: 0.8, unit: "pieces") }
  let!(:other_turkey) { Recipe.create!(menu_item: other, ingredient: turkey, quantity_used: 0.8, unit: "pieces") }
  let!(:single_row) { sandwich.combination_recipes.create!(modifier_ids: [single.id]) }
  let!(:large_row) { sandwich.combination_recipes.create!(modifier_ids: [large.id]) }

  before do
    sign_in owner
    MenuItemModifierGroup.create!(menu_item: sandwich, modifier_group: size, position: 0, recipe_matrix: true)
    [single_row, large_row].each { |row| row.lines.create!(ingredient: turkey, quantity: 0.8, unit: "pieces") }
    single_row.lines.create!(ingredient: strip, quantity: 2, unit: "pieces")
    large_row.lines.create!(ingredient: strip, quantity: 3, unit: "pieces")
  end

  def quantities(ingredient)
    [sandwich.recipes.find_by(ingredient: ingredient)&.quantity_used,
     *[single_row, large_row].map { |row| row.lines.find_by(ingredient: ingredient).quantity }].compact.map(&:to_d)
  end

  it "changes the same line in every saved version and the item recipe, not other items" do
    line = single_row.lines.find_by(ingredient: turkey)
    patch admin_menu_item_combination_recipe_line_path(sandwich, single_row, line), params: { line: { quantity: "1", unit: "pieces" } }

    expect(quantities(turkey)).to eq([1, 1, 1])
    expect(other_turkey.reload.quantity_used).to eq(0.8)
    expect(flash[:notice]).to eq(I18n.t("flash.recipe.updated_in", count: 3))
  end

  it "reaches the saved versions from the item recipe too" do
    patch admin_menu_item_recipe_path(sandwich, item_turkey), params: { recipe: { quantity_used: "2", unit: "pieces" } }

    expect(quantities(turkey)).to eq([2, 2, 2])
  end

  it "leaves a line that already differs" do
    line = single_row.lines.find_by(ingredient: strip)
    patch admin_menu_item_combination_recipe_line_path(sandwich, single_row, line), params: { line: { quantity: "4", unit: "pieces" } }

    expect(quantities(strip)).to eq([4, 3])
    expect(flash[:notice]).to be_nil
  end

  it "skips lines whose quantity already differs from the edited one" do
    large_row.lines.find_by(ingredient: turkey).update!(quantity: 1.5)
    patch admin_menu_item_recipe_path(sandwich, item_turkey), params: { recipe: { quantity_used: "2", unit: "pieces" } }

    expect(quantities(turkey)).to eq([2, 2, 1.5])
  end

  it "changes nothing when one of the lines would be invalid" do
    line = single_row.lines.find_by(ingredient: turkey)
    patch admin_menu_item_combination_recipe_line_path(sandwich, single_row, line), params: { line: { quantity: "0", unit: "pieces" } }

    expect(quantities(turkey)).to eq([0.8, 0.8, 0.8])
    expect(flash[:alert]).to be_present
  end
end
