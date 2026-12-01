# frozen_string_literal: true

require "rails_helper"

# The "Used in" tab lists every place an ingredient is consumed or produced:
# menu item recipes, modifier recipes, combination recipes, manufacturing
# template inputs, and the templates that make it.
RSpec.describe "Ingredient Used in tab", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { Current.company }
  let(:owner) { create(:user, :owner, company: company) }
  let(:frame) { { "Turbo-Frame" => Admin::Inventory::IngredientsController::TAB_FRAME } }
  let(:sauce) { create(:ingredient, company: company, name: "Cheddar sauce", unit: "kg") }
  let(:milk) { create(:ingredient, company: company, name: "Milk", unit: "kg") }
  let(:dip) { create(:ingredient, company: company, name: "Cheese dip", unit: "kg") }
  let(:burger) { create(:menu_item, company: company, name: "Old school") }
  let(:size) { ModifierGroup.create!(company: company, name: "Beef size") }
  let(:double) { size.modifiers.create!(company: company, name: "Double") }

  before do
    sign_in owner
    MenuItemModifierGroup.create!(menu_item: burger, modifier_group: size, position: 0)
    Recipe.create!(menu_item: burger, ingredient: sauce, quantity_used: 0.04, unit: "kg")
    ModifierRecipe.create!(modifier: double, ingredient: sauce, quantity: 0.02, unit: "kg")
    CombinationRecipe.create!(menu_item: burger, modifier_ids: [double.id])
      .lines.create!(ingredient: sauce, quantity: 0.07)

    makes_sauce = ManufacturingTemplate.create!(name: "Make cheddar", output_ingredient: sauce, yield_quantity: 3.7, active: false)
    makes_sauce.manufacturing_template_lines.create!(ingredient: milk, quantity_used: 2, unit: "kg")
    makes_dip = ManufacturingTemplate.create!(name: "Make dip", output_ingredient: dip, yield_quantity: 1, active: false)
    makes_dip.manufacturing_template_lines.create!(ingredient: sauce, quantity_used: 0.5, unit: "kg")
  end

  it "lists every recipe, modifier, combination and template that uses or makes it" do
    get admin_inventory_ingredient_path(sauce, tab: "recipes"), headers: frame

    expect(response).to have_http_status(:ok)
    body = response.body
    expect(body).to include("Old school")
    expect(body).to include("Double", "Beef size")
    expect(body).to include(I18n.t("inventory.ingredients.show.used_in.combinations.title"))
    expect(body).to include("Make dip")
    expect(body).to include(I18n.t("inventory.ingredients.show.used_in.template_outputs.title"), "Make cheddar")
    expect(body).to include(I18n.t("inventory.ingredients.show.used_in.inactive"))
  end

  it "is read-only: no add form and no remove buttons, even for the owner" do
    get admin_inventory_ingredient_path(sauce, tab: "recipes"), headers: frame

    tab = Nokogiri::HTML(response.body).at_css("turbo-frame#ingredient_tab")
    # The tab nav (links + copy-link buttons) is shared by every tab; check the
    # tab's own content only.
    tab.at_css("nav").remove
    expect(tab.css("form, button, input, select, details")).to be_empty
    expect(tab.css("a").map { |a| a["href"] }).to include(admin_menu_item_path(burger))
  end

  it "counts all of them on the tab" do
    get admin_inventory_ingredient_path(sauce, tab: "recipes"), headers: frame

    # menu item + modifier + combination + template input + template output
    expect(response.body).to match(/#{I18n.t("inventory.ingredients.show.tabs.recipes")}\s*<span[^>]*>5</)
  end

  it "shows empty sections for an ingredient used nowhere else" do
    get admin_inventory_ingredient_path(milk, tab: "recipes"), headers: frame

    expect(response.body).to include("Make cheddar")
    expect(response.body).to include(I18n.t("inventory.ingredients.show.used_in.modifiers.empty"))
    expect(response.body).to include(I18n.t("inventory.ingredients.show.used_in.template_outputs.empty"))
  end
end
