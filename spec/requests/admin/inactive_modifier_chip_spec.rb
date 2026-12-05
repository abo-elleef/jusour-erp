# frozen_string_literal: true

require "rails_helper"

# An inactive option still shows on the admin screens that list options, with
# an "Inactive" chip beside it. Selling screens keep leaving it out.
RSpec.describe "Inactive chip on admin screens that list modifier options", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { Current.company }
  let(:owner) { create(:user, :owner, company: company, wages_account_code: 2501) }
  let(:beef) { create(:ingredient, company: company, name: "Beef", unit: "kg", cost_per_unit_cents: 30_000) }
  let(:burger) { create(:menu_item, company: company, name: "Old school", base_price_cents: 10_000) }
  let(:size) { ModifierGroup.create!(company: company, name: "Size") }
  let!(:single) { size.modifiers.create!(company: company, name: "Single") }
  let!(:double) { size.modifiers.create!(company: company, name: "Double", price_adjustment_cents: 3_000, active: false) }
  let(:menu_frame) { { "Turbo-Frame" => Admin::MenuItemsController::TAB_FRAME } }
  let(:chip) { %([data-inactive-modifier="#{double.id}"]) }

  before do
    sign_in owner
    MenuItemModifierGroup.create!(menu_item: burger, modifier_group: size, position: 0)
    Recipe.create!(menu_item: burger, ingredient: beef, quantity_used: 0.1, unit: "kg")
    ModifierRecipe.create!(modifier: double, ingredient: beef, quantity: 0.1, unit: "kg")
    CombinationRecipe.create!(menu_item: burger, modifier_ids: [double.id]).lines.create!(ingredient: beef, quantity: 0.2)
  end

  def chips
    Nokogiri::HTML(response.body).css(chip)
  end

  it "marks the option on the group page and its edit page" do
    get admin_modifier_group_path(size)
    expect(chips.size).to eq(1)
    expect(response.body).not_to include(%(data-inactive-modifier="#{single.id}"))

    get edit_admin_modifier_group_modifier_path(size, double)
    expect(chips.size).to eq(1)
  end

  it "marks the option on the menu item's Recipe tab" do
    get admin_menu_item_path(burger, tab: "recipe"), headers: menu_frame
    expect(chips).not_to be_empty
  end

  it "marks the option on the ingredient's Used in tab" do
    get admin_inventory_ingredient_path(beef, tab: "recipes"),
        headers: { "Turbo-Frame" => Admin::Inventory::IngredientsController::TAB_FRAME }
    expect(chips.size).to eq(2) # modifier recipe + combination recipe
  end

  it "marks the option on promos, and in the promo form's choice list" do
    MenuPromo.create!(company: company, name: "Double deal", menu_item: burger, modifier: double,
                      promo_price_cents: 9_000, starts_at: Time.current, ends_at: 7.days.from_now)
    get admin_menu_promos_path
    expect(chips.size).to eq(1)

    get new_admin_menu_promo_path
    choices = JSON.parse(Nokogiri::HTML(response.body).at_css("[data-promo-modifier-choices-value]")["data-promo-modifier-choices-value"])
    labels = choices[burger.id].to_h { |c| [c["id"], c["label"]] }
    expect(labels[double.id]).to end_with(I18n.t("menu.modifiers.inactive_badge"))
    expect(labels[single.id]).not_to include(I18n.t("menu.modifiers.inactive_badge"))
  end
end
