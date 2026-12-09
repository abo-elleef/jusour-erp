# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Admin upsell rules", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { create(:company) }
  let(:owner) { create(:user, :owner, company: company) }
  let(:chicken) { create(:category, company: company, name: "Chicken") }
  let(:drinks) { create(:category, company: company, name: "Drinks") }
  let(:meal) { create(:menu_item, company: company, category: chicken, name: "Chicken meal") }
  let(:cola) { create(:menu_item, company: company, category: drinks, name: "Cola") }
  let(:size) { ModifierGroup.create!(company: company, name: "Size", required: true) }
  let(:medium) { size.modifiers.create!(name: "Medium") }

  before do
    Current.company = company
    medium
    chicken
    drinks
    cola.menu_item_modifier_groups.create!(modifier_group: size, position: 1)
    sign_in owner
  end

  it "creates a suggestion from the form" do
    get new_admin_upsell_rule_path
    expect(response).to have_http_status(:ok)
    doc = Nokogiri::HTML(response.body)
    expect(doc.at("input[type='hidden'][name='upsell_rule[menu_item_id]']")).to be_present
    expect(doc.at("[data-testid='trigger-categories'] input[value='#{chicken.id}']")).to be_present

    post admin_upsell_rules_path, params: { upsell_rule: {
      menu_item_id: cola.id, modifier_id: medium.id, position: "1", active: "1",
      trigger_category_ids: ["", chicken.id], trigger_menu_item_ids: [""], skip_category_ids: ["", drinks.id]
    } }

    expect(response).to redirect_to(admin_upsell_rules_path)
    rule = UpsellRule.sole
    expect(rule).to have_attributes(menu_item: cola, modifier: medium, trigger_category_ids: [chicken.id],
                                    trigger_menu_item_ids: [], skip_category_ids: [drinks.id])

    follow_redirect!
    row = Nokogiri::HTML(response.body).at("[data-testid='upsell-rule-row']")
    expect(row.text).to include("Cola", "Medium", "Chicken", "Drinks")
    expect(row.at("a[href='#{admin_menu_item_path(cola)}']")).to be_present
  end

  it "refuses an item with a required choice when no choice is picked" do
    post admin_upsell_rules_path, params: { upsell_rule: { menu_item_id: cola.id, modifier_id: "" } }

    expect(response).to have_http_status(:unprocessable_entity)
    expect(UpsellRule.count).to eq(0)
  end

  it "refuses a choice that isn't the item's" do
    other = ModifierGroup.create!(company: company, name: "Sauce").modifiers.create!(name: "Garlic")
    post admin_upsell_rules_path, params: { upsell_rule: { menu_item_id: meal.id, modifier_id: other.id } }

    expect(response).to have_http_status(:unprocessable_entity)
  end

  it "shows 'Every order' for a rule with no trigger" do
    UpsellRule.create!(company: company, menu_item: meal)
    get admin_upsell_rules_path

    expect(response.body).to include(I18n.t("admin.upsell_rules.every_order"))
  end

  it "lists Upsell in the Menu sidebar" do
    get admin_upsell_rules_path

    expect(Nokogiri::HTML(response.body).css("a[href='#{admin_upsell_rules_path}']")).to be_present
  end
end
