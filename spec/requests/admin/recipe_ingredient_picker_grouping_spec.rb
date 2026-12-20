# frozen_string_literal: true

require "rails_helper"

# The recipe ingredient pickers (menu item, combination row, modifier) list
# ingredients under their category: categories in their own drag-and-drop
# order, names alphabetical inside each, and every option carries `group` so
# searchable-select draws the headers.
RSpec.describe "Recipe ingredient picker grouping", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { Current.company }
  let(:owner) { create(:user, :owner, company: company, wages_account_code: 2501) }
  # Position puts Veg before Meat although "Meat" sorts first by name.
  let(:veg) { IngredientCategory.create!(name: "Veg", position: 1, company: company) }
  let(:meat) { IngredientCategory.create!(name: "Meat", position: 2, company: company) }
  let!(:tomato) { create(:ingredient, company: company, name: "Tomato", ingredient_category: veg) }
  let!(:beef) { create(:ingredient, company: company, name: "Beef", ingredient_category: meat) }
  let!(:onion) { create(:ingredient, company: company, name: "Onion", ingredient_category: veg) }
  let(:sandwich) { create(:menu_item, company: company, name: "Sandwich") }

  before { sign_in owner }

  def picker_options
    node = Nokogiri::HTML(response.body).at_css("form[data-searchable-select-options]")
    JSON.parse(node["data-searchable-select-options"])
  end

  def expect_grouped_options
    expect(response).to have_http_status(:ok)
    options = picker_options
    expect(options.map { |o| o["label"] }).to eq(%w[Onion Tomato Beef])
    expect(options.map { |o| o["group"] }).to eq(%w[Veg Veg Meat])
    expect(options.map { |o| o["keywords"] }).to eq(%w[Veg Veg Meat]) # typing a category finds its items
  end

  it "groups the menu item recipe picker by category" do
    get admin_menu_item_path(sandwich, tab: "recipe", edit: 1), headers: { "Turbo-Frame" => Admin::MenuItemsController::TAB_FRAME }
    expect_grouped_options
  end

  it "groups the modifier recipe picker by category" do
    group = ModifierGroup.create!(company: company, name: "Size")
    double = group.modifiers.create!(company: company, name: "Double")

    get edit_admin_modifier_group_modifier_path(group, double)
    expect_grouped_options
  end

  it "groups the combination recipe picker by category" do
    size = ModifierGroup.create!(company: company, name: "Size", required: true)
    size.modifiers.create!(company: company, name: "Single", position: 0)
    double = size.modifiers.create!(company: company, name: "Double", position: 1)
    MenuItemModifierGroup.create!(menu_item: sandwich, modifier_group: size, position: 0)
    MenuItemModifierGroup.find_by!(menu_item: sandwich, modifier_group: size).update!(recipe_matrix: true)
    post admin_menu_item_combination_recipes_path(sandwich), params: { modifier_ids: [double.id] }
    recipe = sandwich.combination_recipes.sole

    # The open row's add form; the item recipe's comes first on the tab.
    get admin_menu_item_path(sandwich, tab: "recipe", open: recipe.modifier_ids.join(",")),
      headers: { "Turbo-Frame" => Admin::MenuItemsController::TAB_FRAME }
    node = Nokogiri::HTML(response.body).at_css("[data-matrix-panel] form[data-searchable-select-options]")
    options = JSON.parse(node["data-searchable-select-options"])
    expect(options.map { |o| o["group"] }.uniq).to eq(%w[Veg Meat])
  end

  describe "saved recipe lines" do
    before do
      [beef, tomato, onion].each { |i| Recipe.create!(menu_item: sandwich, ingredient: i, quantity_used: 1, unit: i.unit) }
    end

    # Category headers followed by their lines, as one flat list of texts.
    def grouped_lines(selector)
      Nokogiri::HTML(response.body).css(selector).map do |node|
        node.key?("data-recipe-category") ? "## #{node.text.strip}" : node.at_css("a").text.strip
      end
    end

    it "lists them under their category on the recipe tab" do
      get admin_menu_item_path(sandwich, tab: "recipe", edit: 1), headers: { "Turbo-Frame" => Admin::MenuItemsController::TAB_FRAME }
      expect(grouped_lines("table tbody > tr")).to eq(["## Veg", "Onion", "Tomato", "## Meat", "Beef"])
    end
  end
end
