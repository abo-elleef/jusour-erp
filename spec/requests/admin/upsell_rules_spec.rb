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
    meal
    drinks
    cola.menu_item_modifier_groups.create!(modifier_group: size, position: 1)
    sign_in owner
  end

  it "creates a suggestion from the form" do
    get new_admin_upsell_rule_path
    expect(response).to have_http_status(:ok)
    doc = Nokogiri::HTML(response.body)
    expect(doc.at("input[type='hidden'][name='upsell_rule[menu_item_id]']")).to be_present
    expect(doc.at("[data-testid='trigger-items'] input[value='#{meal.id}']")).to be_present
    expect(doc.at("[data-testid='skip-items'] input[value='#{cola.id}']")).to be_present

    post admin_upsell_rules_path, params: { upsell_rule: {
      menu_item_id: cola.id, modifier_id: medium.id, position: "1", active: "1",
      trigger_menu_item_ids: ["", meal.id], skip_menu_item_ids: ["", cola.id]
    } }

    expect(response).to redirect_to(admin_upsell_rules_path)
    rule = UpsellRule.sole
    expect(rule).to have_attributes(menu_item: cola, modifier: medium,
                                    trigger_menu_item_ids: [meal.id], skip_menu_item_ids: [cola.id])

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

  it "filters by status and switches a rule off in place" do
    on = UpsellRule.create!(company: company, menu_item: meal, position: 1)
    off = UpsellRule.create!(company: company, menu_item: meal, position: 2, active: false)

    get admin_upsell_rules_path(status: "off")
    rows = Nokogiri::HTML(response.body).css("[data-testid='upsell-rule-row']")
    expect(rows.size).to eq(1)
    expect(response.body).to include(ActionView::RecordIdentifier.dom_id(off))

    patch admin_upsell_rule_path(on), params: { upsell_rule: { active: false } },
                                      headers: { "Turbo-Frame" => ActionView::RecordIdentifier.dom_id(on) }
    expect(response).to have_http_status(:ok)
    expect(response.body).to include(%(id="#{ActionView::RecordIdentifier.dom_id(on)}"))
    expect(on.reload.active).to be(false)
  end

  it "shows a fully picked category as one chip, and single items otherwise" do
    wings = create(:menu_item, company: company, category: chicken, name: "Wings")
    UpsellRule.create!(company: company, menu_item: cola, modifier: medium,
                       trigger_menu_item_ids: [meal.id, wings.id], skip_menu_item_ids: [meal.id])
    get admin_upsell_rules_path

    row = Nokogiri::HTML(response.body).at("[data-testid='upsell-rule-row']")
    expect(row.at("a[href='#{edit_admin_category_path(chicken)}']").text).to include("Chicken")
    expect(row.at("a[href='#{admin_menu_item_path(meal)}']").text).to eq("Chicken meal")
    expect(row.at("a[href='#{admin_menu_item_path(wings)}']")).to be_nil
  end

  # A hidden (sr-only) input is absolutely positioned: without a positioned
  # label it sits outside the scroll area, and focusing it scrolls the whole
  # page out of view.
  it "keeps every hidden checkbox inside a positioned label" do
    meal
    rule = UpsellRule.create!(company: company, menu_item: cola, modifier: medium)

    [edit_admin_upsell_rule_path(rule), admin_upsell_rules_path].each do |path|
      get path
      inputs = Nokogiri::HTML(response.body).css("main input.sr-only")
      expect(inputs).not_to be_empty
      loose = inputs.reject { |input| input.ancestors("label").first&.classes&.include?("relative") }
      expect(loose.map { |input| input["name"] }).to eq([])
    end
  end
end
