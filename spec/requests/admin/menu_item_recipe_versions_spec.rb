# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Menu item Recipe tab: versions side by side", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { Current.company }
  let(:owner) { create(:user, :owner, company: company, wages_account_code: 2501) }
  let!(:location) { create(:location, company: company, name: "Downtown") }
  let!(:bun) { create(:ingredient, company: company, name: "Bun", unit: "pieces", cost_per_unit_cents: 900) }
  let!(:cold) { create(:ingredient, company: company, name: "Cold strip", unit: "pieces", cost_per_unit_cents: 1_000) }
  let!(:hot) { create(:ingredient, company: company, name: "Hot strip", unit: "pieces", cost_per_unit_cents: 1_100) }
  let!(:sandwich) { create(:menu_item, company: company, name: "Ranchy", base_price_cents: 10_000) }
  let!(:spice) { ModifierGroup.create!(company: company, name: "Spice", required: true) }
  let!(:size) { ModifierGroup.create!(company: company, name: "Size", required: true) }
  let!(:spicy) { spice.modifiers.create!(company: company, name: "Spicy", position: 0) }
  let!(:mild) { spice.modifiers.create!(company: company, name: "Not spicy", position: 1) }
  let!(:single) { size.modifiers.create!(company: company, name: "Single", position: 0) }
  let!(:large) { size.modifiers.create!(company: company, name: "Large", position: 1, price_adjustment_cents: 2_500) }
  let(:frame) { { "Turbo-Frame" => Admin::MenuItemsController::TAB_FRAME } }

  before do
    sign_in owner
    Recipe.create!(menu_item: sandwich, ingredient: bun, quantity_used: 1, unit: "pieces")
    ModifierRecipe.create!(modifier: spicy, ingredient: hot, quantity: 2, unit: "pieces")
    ModifierRecipe.create!(modifier: mild, ingredient: cold, quantity: 2, unit: "pieces")
    [spice, size].each_with_index do |group, index|
      MenuItemModifierGroup.create!(menu_item: sandwich, modifier_group: group, position: index, recipe_matrix: true)
    end
    row = sandwich.combination_recipes.create!(modifier_ids: [mild.id, large.id])
    row.lines.create!(ingredient: bun, quantity: 1, unit: "pieces")
    row.lines.create!(ingredient: cold, quantity: 3, unit: "pieces")
    sandwich.location_menu_items.create!(location: location, available: true, price_override_cents: 12_000)
  end

  def tab
    get admin_menu_item_path(sandwich, tab: "recipe"), headers: frame
    expect(response).to have_http_status(:ok)
    Nokogiri::HTML(response.body)
  end

  # Without the marks that keep a sign on the left of its number in Arabic.
  def shown(node) = node.text.squish.delete("\u2066\u2069")
  def cells(row) = row.css("td").map { |td| shown(td) }

  it "compares every version with the one saved as standard, shown first" do
    patch admin_menu_item_standard_version_path(sandwich), params: { modifier_ids: [mild.id, single.id] }
    expect(response).to redirect_to(admin_menu_item_path(sandwich, tab: "recipe"))

    table = tab.at_css("[data-versions-table]")
    expect(table.css("[data-version]").map { |th| th.css("span.block").map(&:text).join(" ") })
      .to eq(["Not spicy Single", "Spicy Single", "Spicy Large", "Not spicy Large"])
    expect(table.css("[data-version]").first.text).to include(I18n.t("menu.recipe_versions.standard"))
    expect(table.css("[data-version]").first.at_css("form")).to be_nil
    expect(cells(table.at_css("[data-versions-cost]"))).to eq(["29.00", "31.00 +2.00", "31.00 +2.00", "39.00 +10.00"])
    # The branch's own price, plus the Large option's.
    expect(cells(table.at_css("[data-versions-price]")).map { |t| t[/[\d.]+\z/] }).to eq(%w[120.00 120.00 145.00 145.00])

    differing = table.css("[data-versions-differing]").to_h { |tr| [tr.at_css("th").text.squish, cells(tr).map { |t| t[/\A[\d.]+/] }] }
    expect(differing).to eq("Cold strip" => ["2", nil, nil, "3"], "Hot strip" => [nil, "2", "2", nil])
  end

  it "lists shared ingredients once, and each version's changes for a phone" do
    patch admin_menu_item_standard_version_path(sandwich), params: { modifier_ids: [mild.id, single.id] }
    doc = tab
    shared = doc.at_css("[data-versions-shared]")
    expect(shared.css("tbody a").map(&:text)).to eq(["Bun"])
    expect(shared.at_css("thead").text).to include("9.00")
    spicy_single = doc.css("[data-versions-list] li")[1]
    # Each strip has its own category, whose order varies between runs.
    changes = spicy_single.css("p").drop(1).map { |p| [p.text.squish[/\A[+\-−\d.]+/], shown(p.at_css("[data-version-line-cost]"))] }
    expect(changes).to contain_exactly(["-2", "-20.00"], ["+2", "+22.00"])
    expect(doc.css("[data-versions-list] li").first.css("[data-version-line-cost]").map { |c| c.text.squish }).to eq(["20.00"])

    cold_row = doc.css("[data-versions-differing]").find { |row| row.at_css("th").text.include?("Cold strip") }
    expect(cold_row.css("[data-version-line-cost]").map { |c| c.text.squish }).to eq(["20.00", "30.00"])
  end

  it "groups the ingredients by category, dearest first in each, reading and editing" do
    bread = create(:ingredient_category, company: company, name: "Bread", position: 1)
    sauces = create(:ingredient_category, company: company, name: "Sauces", position: 2)
    chicken = create(:ingredient_category, company: company, name: "Chicken", position: 3)
    bun.update!(ingredient_category: bread)
    [cold, hot].each { |strip| strip.update!(ingredient_category: chicken) }
    # By name Aioli leads; by line cost Mayo does, though its unit cost is lower.
    { "Aioli" => [300, 1], "Mayo" => [200, 3] }.each do |name, (cost, quantity)|
      sauce = create(:ingredient, company: company, name: name, unit: "pieces", cost_per_unit_cents: cost, ingredient_category: sauces)
      Recipe.create!(menu_item: sandwich, ingredient: sauce, quantity_used: quantity, unit: "pieces")
      sandwich.combination_recipes.sole.lines.create!(ingredient: sauce, quantity: quantity, unit: "pieces")
    end
    rows = ->(scope) { scope.css("tr[data-recipe-category] th, a[href*='/inventory/ingredients/']").map { |el| el.text.squish } }
    recipe = ["Bread", "Bun", "Sauces", "Mayo", "Aioli"]

    doc = tab
    expect(rows.(doc.at_css("[data-versions-shared]"))).to eq(recipe)
    # Cold strip costs up to 30.00 (Large), Hot strip 22.00.
    expect(rows.(doc.at_css("[data-versions-table]"))).to eq(["Chicken", "Cold strip", "Hot strip"])
    expect(doc.css("[data-versions-list] li").map { |li| li.css("[data-recipe-category]").map(&:text) }).to all(eq(["Chicken"]).or(eq([])))

    get admin_menu_item_path(sandwich, tab: "recipe", edit: 1), headers: frame
    expect(rows.(Nokogiri::HTML(response.body).at_css("section"))).to eq(recipe)
  end

  it "uses the first choices until a standard is picked, and skips inactive ones" do
    expect(tab.css("[data-versions-table] [data-version]").first.text).to include("Spicy", "Single")
    MenuItemModifierGroup.find_by!(menu_item: sandwich, modifier_group: size).update!(standard_modifier: large)
    large.update!(active: false)
    headers = tab.css("[data-versions-table] [data-version]")
    expect(headers.size).to eq(2)
    expect(headers.text).not_to include("Large")
  end

  it "keeps the saved recipes when the standard changes, and refuses another group's option" do
    expect { patch admin_menu_item_standard_version_path(sandwich), params: { modifier_ids: [mild.id] } }
      .not_to change { sandwich.combination_recipes.reload.count }
    attachment = MenuItemModifierGroup.find_by!(menu_item: sandwich, modifier_group: size)
    expect(attachment.update(standard_modifier: mild)).to be(false)
  end

  it "costs add-ons on the standard version" do
    extras = ModifierGroup.create!(company: company, name: "Extras", multi_select: true)
    extra = extras.modifiers.create!(company: company, name: "Extra strip")
    ModifierRecipe.create!(modifier: extra, ingredient: cold, quantity: 1, unit: "pieces")
    MenuItemModifierGroup.create!(menu_item: sandwich, modifier_group: extras, position: 2)
    patch admin_menu_item_standard_version_path(sandwich), params: { modifier_ids: [mild.id, single.id] }
    expect(tab.css("[data-option-effect]").sole.text.squish).to include("39.00", "+10.00", I18n.t("menu.recipe_versions.vs_standard_html", amount: "+10.00"))
  end

  it "lists the versions when there are too many to sit side by side" do
    6.times { |i| size.modifiers.create!(company: company, name: "Size #{i}", position: i + 2) }
    doc = tab
    expect(doc.at_css("[data-versions-table]")).to be_nil
    expect(doc.css("[data-versions-list] li").size).to eq(16)
  end

  it "offers no standard picker to those who may not edit, and refuses the change" do
    allow_any_instance_of(MenuItemPolicy).to receive(:update?).and_return(false)
    doc = tab
    expect(doc.at_css("[data-recipe-versions]")).to be_present
    expect(doc.css("[data-recipe-versions] form")).to be_empty
    patch admin_menu_item_standard_version_path(sandwich), params: { modifier_ids: [mild.id] }
    expect(MenuItemModifierGroup.where(menu_item: sandwich).pluck(:standard_modifier_id)).to all(be_nil)
  end

  describe "reading and editing as two views" do
    def edit_tab(**params)
      get admin_menu_item_path(sandwich, tab: "recipe", **params), headers: frame
      Nokogiri::HTML(response.body)
    end

    it "opens on the versions, with the form behind Edit and the way back behind Done" do
      view = tab
      expect(view.at_css("[data-recipe-versions]")).to be_present
      expect(view.css("input[name='recipe[quantity_used]'], #recipe-matrix")).to be_empty
      expect(view.at_css("a[data-recipe-edit]")["href"]).to eq(admin_menu_item_path(sandwich, tab: "recipe", edit: 1))

      form = edit_tab(edit: 1)
      expect(form.at_css("[data-recipe-versions]")).to be_nil
      expect(form.at_css("input[name='recipe[quantity_used]']")).to be_present
      expect(form.at_css("#recipe-matrix")).to be_present
      expect(form.at_css("a[data-recipe-done]")["href"]).to eq(admin_menu_item_path(sandwich, tab: "recipe"))
    end

    it "marks item recipe lines no saved version shares, once every sellable version is saved" do
      marked = -> { edit_tab(edit: 1).css("[data-item-line-unmatched]").map { |mark| mark.ancestors("td").first.at_css("a").text } }
      sandwich.recipes.sole.update!(quantity_used: 2)
      expect(marked.call).to be_empty

      [[spicy, single], [spicy, large], [mild, single]].each do |choices|
        sandwich.combination_recipes.create!(modifier_ids: choices.map(&:id)).lines.create!(ingredient: bun, quantity: 1, unit: "pieces")
      end
      expect(marked.call).to eq(["Bun"])

      size.modifiers.create!(company: company, name: "Family", position: 2, active: false)
      expect(marked.call).to eq(["Bun"])

      sandwich.recipes.sole.update!(quantity_used: 1)
      expect(marked.call).to be_empty

      sandwich.recipes.sole.update!(quantity_used: 2)
      size.modifiers.create!(company: company, name: "Double", position: 3)
      expect(marked.call).to be_empty
    end

    it "stays in the form after a save, and when a row is opened or closed" do
      line = sandwich.recipes.sole
      patch admin_menu_item_recipe_path(sandwich, line), params: { recipe: { quantity_used: "2" } }
      expect(response).to redirect_to(admin_menu_item_path(sandwich, tab: "recipe", edit: 1))

      opened = edit_tab(open: [spicy.id, single.id].sort.join(","))
      expect(opened.at_css("[data-matrix-panel]")).to be_present
      expect(opened.at_css("a[data-recipe-done]")).to be_present
      expect(opened.at_css("a[data-matrix-toggle][aria-expanded='true']")["href"]).to include("edit=1")
    end

    it "never shows the form to those who may not edit" do
      allow_any_instance_of(MenuItemPolicy).to receive(:update?).and_return(false)
      doc = edit_tab(edit: 1)
      expect(doc.at_css("[data-recipe-versions]")).to be_present
      expect(doc.css("form, a[data-recipe-edit]")).to be_empty
    end

    it "reads an item without versions as a plain recipe" do
      sandwich.menu_item_modifier_groups.destroy_all
      doc = edit_tab
      expect(doc.at_css("[data-recipe-summary]")).to be_present
      expect(doc.css("form")).to be_empty
      expect(doc.at_css("a[data-recipe-edit]")).to be_present
    end
  end

  describe "a meal whose pieces are split between choices" do
    let!(:meal) { create(:menu_item, company: company, name: "Family", base_price_cents: 60_000) }
    let!(:pieces) { ModifierGroup.create!(company: company, name: "Hot or cold", required: true, split: true) }
    let!(:all_hot) { pieces.modifiers.create!(company: company, name: "Hot", position: 0, price_adjustment_cents: 100) }
    let!(:all_cold) { pieces.modifiers.create!(company: company, name: "Cold", position: 1) }

    before do
      Recipe.create!(menu_item: meal, ingredient: bun, quantity_used: 2, unit: "pieces")
      ModifierRecipe.create!(modifier: all_hot, ingredient: hot, quantity: 1, unit: "pieces")
      ModifierRecipe.create!(modifier: all_cold, ingredient: cold, quantity: 1, unit: "pieces")
      MenuItemModifierGroup.create!(menu_item: meal, modifier_group: pieces, position: 0, split_count: 12)
    end

    def meal_tab
      get admin_menu_item_path(meal, tab: "recipe"), headers: frame
      Nokogiri::HTML(response.body)
    end

    it "compares all pieces on each choice, the piece cost spelled out" do
      doc = meal_tab
      table = doc.at_css("[data-versions-table]")
      expect(table.css("[data-version]").map { |th| th.at_css("span.block").text }).to eq(["Hot ×12", "Cold ×12"])
      # 2 buns 18.00 + 12 × 11.00, or + 12 × 10.00.
      expect(cells(table.at_css("[data-versions-cost]"))).to eq(["150.00", "138.00 −12.00"])
      expect(cells(table.at_css("[data-versions-price]"))).to eq(["612.00", "600.00"])
      hot_cell, cold_cell = cells(table.at_css("[data-versions-pieces]"))
      expect(hot_cell).to include("11.00", "12 × 11.00 = 132.00", "+1.00")
      expect(cold_cell).to include("12 × 10.00 = 120.00")
      expect(doc.css("[data-option-effect]")).to be_empty
    end

    it "lists the per-piece choices in the form, each linking to where its recipe is edited" do
      other = create(:menu_item, company: company, name: "Snack box")
      MenuItemModifierGroup.create!(menu_item: other, modifier_group: pieces, position: 0, split_count: 2)
      expect(meal_tab.css("[data-option-recipes]")).to be_empty

      get admin_menu_item_path(meal, tab: "recipe", edit: 1), headers: frame
      section = Nokogiri::HTML(response.body).at_css("[data-option-recipes='#{pieces.id}']")
      expect(section.at_css("[data-option-recipes-shared]").text)
        .to eq(I18n.t("menu.recipe_versions.used_by_items", count: 2, locale: :ar))
      row = section.at_css("[data-option-recipe='#{all_hot.id}']")
      expect(row.text.squish).to include("Hot", "+1", hot.name, I18n.t("admin.menu_items.show.option_effects.per_piece", locale: :ar))
      link = row.at_css("a[href='#{edit_admin_modifier_group_modifier_path(pieces, all_hot)}']")
      expect(link["data-turbo-frame"]).to eq("_top")
    end

    it "counts every split group's pieces in each total" do
      strips = ModifierGroup.create!(company: company, name: "Strips", required: true, split: true)
      %w[A B].each_with_index do |name, i|
        option = strips.modifiers.create!(company: company, name: name, position: i)
        ModifierRecipe.create!(modifier: option, ingredient: bun, quantity: 1, unit: "pieces")
      end
      MenuItemModifierGroup.create!(menu_item: meal, modifier_group: strips, position: 1, split_count: 2)
      # 2 buns + 12 hot + 2 strips at 9.00 each.
      expect(cells(meal_tab.at_css("[data-versions-cost]")).first).to eq("168.00")
    end
  end
end
