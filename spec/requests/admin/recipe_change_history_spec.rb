# frozen_string_literal: true

require "rails_helper"

# Recipe lines (item, option, combination) and manufacturing templates keep an
# audit trail, shown on the item's History tab, under the option's recipe, and
# on the template page. Each child row names its ingredient (and combination).
RSpec.describe "Recipe and manufacturing template change history", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { Current.company }
  let(:owner) { create(:user, :owner, company: company, wages_account_code: 2501, name: "Rania Owner") }
  let(:beef) { create(:ingredient, company: company, name: "Beef", unit: "kg", cost_per_unit_cents: 30_000) }
  let(:bun) { create(:ingredient, company: company, name: "Bun", unit: "pieces", cost_per_unit_cents: 500) }
  let(:burger) { create(:menu_item, company: company, name: "Old school", base_price_cents: 10_000) }
  let(:size) { ModifierGroup.create!(company: company, name: "Size") }
  let!(:double) { size.modifiers.create!(company: company, name: "Double", price_adjustment_cents: 3_000) }
  let(:history_frame) { { "Turbo-Frame" => Admin::MenuItemsController::TAB_FRAME } }

  before { sign_in owner }

  def history_text
    get admin_menu_item_path(burger, tab: "history"), headers: history_frame
    expect(response).to have_http_status(:ok)
    Nokogiri::HTML(response.body).text.squish
  end

  it "logs item recipe lines added, changed and removed, with who and which ingredient" do
    post admin_menu_item_recipes_path(burger), params: { recipe: { ingredient_id: beef.id, quantity_used: "0.1", unit: "kg" } }
    recipe = burger.recipes.sole
    patch admin_menu_item_recipe_path(burger, recipe), params: { recipe: { quantity_used: "0.15" } }
    delete admin_menu_item_recipe_path(burger, recipe)

    audits = Audited::Audit.where(auditable_type: "Recipe", auditable_id: recipe.id).order(:version)
    expect(audits.map(&:action)).to eq(%w[create update destroy])
    expect(audits.map(&:associated)).to all(eq(burger))
    expect(audits.map(&:user)).to all(eq(owner))
    expect(audits.second.audited_changes["quantity_used"].map(&:to_d)).to eq([0.1.to_d, 0.15.to_d])

    text = history_text
    expect(text).to include("Beef")
    expect(text).to include("Rania Owner")
    expect(text).to include(I18n.t("accounting.audit_history.actions.destroy"))
    expect(text).to include(I18n.t("accounting.audit_history.fields.quantity_used"))
  end

  it "names a deleted line's ingredient on its earlier update rows" do
    recipe = Recipe.create!(menu_item: burger, ingredient: bun, quantity_used: 1, unit: "pieces")
    recipe.update!(quantity_used: 2)
    recipe.destroy!
    update_audit = Audited::Audit.find_by!(auditable_type: "Recipe", auditable_id: recipe.id, action: "update")

    expect(ApplicationController.helpers.audit_subject(update_audit.reload)).to eq("Bun")
  end

  it "logs combination recipes and their lines on the item's history, naming the combination" do
    combo = CombinationRecipe.create!(menu_item: burger, modifier_ids: [double.id])
    line = combo.lines.create!(ingredient: beef, quantity: 0.2)
    line.update!(quantity: 0.25)

    expect(burger.associated_audits.where(auditable_type: "CombinationRecipeLine").count).to eq(2)
    expect(burger.associated_audits.where(auditable_type: "CombinationRecipe").count).to eq(1)
    text = history_text
    expect(text).to include(I18n.t("accounting.audit_history.combination", options: "Double"))
    expect(text).to include("#{I18n.t('accounting.audit_history.combination', options: 'Double')} — Beef")
  end

  it "logs option recipe lines and shows them on the option's edit page" do
    post admin_modifier_group_modifier_modifier_recipes_path(size, double),
         params: { modifier_recipe: { ingredient_id: beef.id, quantity: "0.1", unit: "kg" } }
    expect(double.associated_audits.where(action: "create").count).to eq(1)

    get edit_admin_modifier_group_modifier_path(size, double)
    expect(response).to have_http_status(:ok)
    text = Nokogiri::HTML(response.body).text.squish
    expect(text).to include(I18n.t("accounting.audit_history.recipe_title"))
    expect(text).to include("Beef")
  end

  it "logs manufacturing templates and their lines and shows them on the template page" do
    output = create(:ingredient, company: company, name: "Patties", unit: "kg")
    template = ManufacturingTemplate.create!(company: company, name: "Patty batch", output_ingredient: output,
      yield_quantity: 5, active: false)
    line = template.manufacturing_template_lines.create!(ingredient: beef, quantity_used: 4, unit: "kg")
    line.update!(quantity_used: 4.5)
    template.update!(yield_quantity: 6)

    expect(template.audits.pluck(:action)).to eq(%w[create update])
    expect(template.associated_audits.where(auditable_type: "ManufacturingTemplateLine").count).to eq(2)

    get admin_inventory_manufacturing_template_path(template, tab: "history"),
        headers: { "Turbo-Frame" => Admin::Inventory::ManufacturingTemplatesController::TAB_FRAME }
    expect(response).to have_http_status(:ok)
    text = Nokogiri::HTML(response.body).text.squish
    expect(text).to include(I18n.t("accounting.audit_history.fields.yield_quantity"))
    expect(text).to include("Beef")
  end
end
