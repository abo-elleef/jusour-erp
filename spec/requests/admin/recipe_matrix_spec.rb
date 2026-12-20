# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Admin recipe matrix", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { Current.company }
  let(:owner) { create(:user, :owner, company: company, wages_account_code: 2501) }
  let(:meat) { create(:ingredient, company: company, name: "Beef", unit: "kg", cost_per_unit_cents: 30_000) }
  let(:bun) { create(:ingredient, company: company, name: "Bun", unit: "pieces", cost_per_unit_cents: 200) }
  let(:sauce) { create(:ingredient, company: company, name: "Regular sauce", unit: "kg", cost_per_unit_cents: 5_000) }
  let!(:hot_sauce) { create(:ingredient, company: company, name: "Hot sauce", unit: "kg", cost_per_unit_cents: 8_000) }
  let(:sandwich) { create(:menu_item, company: company, name: "Sandwich") }
  let(:size) { ModifierGroup.create!(company: company, name: "Size", required: true) }
  let(:spice) { ModifierGroup.create!(company: company, name: "Spice", required: true) }
  let(:extras) { ModifierGroup.create!(company: company, name: "Extras", multi_select: true) }
  let!(:single) { size.modifiers.create!(company: company, name: "Single", position: 0) }
  let!(:double) { size.modifiers.create!(company: company, name: "Double", position: 1) }
  let!(:not_spicy) { spice.modifiers.create!(company: company, name: "Not spicy", position: 0) }
  let!(:spicy) { spice.modifiers.create!(company: company, name: "Spicy", position: 1) }

  before do
    sign_in owner
    Recipe.create!(menu_item: sandwich, ingredient: meat, quantity_used: 0.1, unit: "kg")
    Recipe.create!(menu_item: sandwich, ingredient: bun, quantity_used: 1, unit: "pieces")
    Recipe.create!(menu_item: sandwich, ingredient: sauce, quantity_used: 0.02, unit: "kg")
    ModifierRecipe.create!(modifier: double, ingredient: meat, quantity: 0.1, unit: "kg")
    [size, spice, extras].each_with_index do |group, i|
      MenuItemModifierGroup.create!(menu_item: sandwich, modifier_group: group, position: i)
    end
  end

  let(:frame) { { "Turbo-Frame" => Admin::MenuItemsController::TAB_FRAME } }

  # The Options tab's form: every group stays on the item; the given ones give
  # each choice its own recipe.
  def own_recipe(*groups)
    patch admin_menu_item_path(sandwich), params: {
      section: "options",
      menu_item: { modifier_group_ids: ["", size.id, spice.id, extras.id], recipe_matrix_ids: ["", *groups.map(&:id)] }
    }
  end

  def recipe_tab(**params)
    get admin_menu_item_path(sandwich, tab: "recipe", edit: 1, **params), headers: frame
    Nokogiri::HTML(response.body)
  end

  def matrix_rows
    get admin_menu_item_path(sandwich, tab: "recipe", edit: 1), headers: { "Turbo-Frame" => Admin::MenuItemsController::TAB_FRAME }
    Nokogiri::HTML(response.body).css("#recipe-matrix tr[data-matrix-row]").map { |tr| tr.text.squish }
  end

  it "switches on the groups whose choices have their own recipe and lists every combination" do
    own_recipe(size, spice)
    expect(response).to redirect_to(admin_menu_item_path(sandwich, tab: "options"))
    expect(sandwich.menu_item_modifier_groups.where(recipe_matrix: true).map(&:modifier_group)).to contain_exactly(size, spice)

    rows = matrix_rows
    expect(rows.size).to eq(4)
    # Each row lists only what differs from the item recipe (0.1 beef, 1 bun,
    # 0.02 sauce = 33.00): Double adds 0.1 beef, so 63.00 in full.
    double = rows.find { |r| r.start_with?("Double Spicy") }
    expect(double).to include("+0.1", "Beef", "63.00", "+30.00")
    expect(double).not_to include("Regular sauce", "Bun")
    expect(rows.find { |r| r.start_with?("Single Not spicy") })
      .to include(I18n.t("menu.recipe_matrix.same_as_base", locale: :ar), "33.00")
  end

  it "shows each row's selling price and food cost %" do
    sandwich.update!(base_price_cents: 10_000)
    double.update!(price_adjustment_cents: 3_000)
    MenuItemModifierGroup.find_by!(menu_item: sandwich, modifier_group: size).update!(recipe_matrix: true)

    get admin_menu_item_path(sandwich, tab: "recipe", edit: 1), headers: frame
    rows = Nokogiri::HTML(response.body).css("#recipe-matrix tr[data-matrix-row]")
    figures = rows.to_h do |tr|
      [tr.at_css("td").text.strip, [tr.at_css("[data-matrix-price]").text.strip, tr.at_css("[data-matrix-food-cost-pct]").text.strip]]
    end
    # Single: 0.1 kg beef 30.00 + bun 2.00 + sauce 1.00 = 33.00 of 100.00.
    # Double: one more 0.1 kg beef = 63.00 of 100.00 + 30.00.
    expect(figures).to eq("Single" => ["100.00", "33.0%"], "Double" => ["130.00", "48.5%"])
  end

  it "prices each row per selling branch against that branch's own target" do
    sandwich.update!(base_price_cents: 10_000)
    double.update!(price_adjustment_cents: 3_000)
    MenuItemModifierGroup.find_by!(menu_item: sandwich, modifier_group: size).update!(recipe_matrix: true)
    mall = create(:location, company: company, name: "Mall", food_cost_target_pct: 40)
    sandwich.location_menu_items.create!(location: mall, available: true, price_override_cents: 12_000)
    airport = create(:location, company: company, name: "Airport")
    sandwich.location_menu_items.create!(location: airport, available: false)

    get admin_menu_item_path(sandwich, tab: "recipe", edit: 1), headers: frame
    double_row = Nokogiri::HTML(response.body).css("#recipe-matrix tr[data-matrix-row]")
      .find { |tr| tr.at_css("td").text.strip == "Double" }
    # Mall sells it at 120.00: Double is 150.00, 63.00 / 150.00 = 42.0%, above
    # Mall's 40. Airport has it off sale, so no line.
    expect(double_row.css("[data-matrix-price] [data-branch]").map { |l| l.text.squish }).to eq(["Mall 150.00"])
    pct = double_row.at_css("[data-matrix-food-cost-pct] [data-branch='#{mall.id}']")
    expect(pct.text.squish).to eq("⚠ 42.0%")
    expect(pct.at_css("[data-food-cost-warning]")["title"]).to include("40%")
  end

  it "refuses the switch on a multiple-choice group" do
    own_recipe(extras)
    expect(response).to have_http_status(:unprocessable_entity)
    expect(sandwich.menu_item_modifier_groups.where(recipe_matrix: true)).to be_empty
  end

  it "offers the switch only on single-choice groups, and asks first when custom rows would go" do
    doc = Nokogiri::HTML(get(admin_menu_item_path(sandwich, tab: "options"), headers: frame) && response.body)
    switches = doc.css("input[name='menu_item[recipe_matrix_ids][]'][type=checkbox]").map { |i| i["value"] }
    expect(switches).to contain_exactly(size.id, spice.id)
    expect(doc.at_css("form[data-controller='confirm-change']")["data-confirm-change-message-value"]).to be_blank

    own_recipe(size)
    sandwich.combination_recipes.create!(modifier_ids: [double.id])
    get admin_menu_item_path(sandwich, tab: "options"), headers: frame
    expect(Nokogiri::HTML(response.body).at_css("form[data-controller='confirm-change']")["data-confirm-change-message-value"]).to be_present
  end

  it "points to the Options tab when no group has its own recipe" do
    link = recipe_tab.at_css(%(#recipe-matrix a[href="#{admin_menu_item_path(sandwich, tab: "options")}"]))
    expect(link).to be_present
  end

  it "flags a combination whose food cost is too high" do
    sandwich.update!(base_price_cents: 4_000) # Double: 63.00 of 40.00
    own_recipe(size)
    rows = recipe_tab.css("#recipe-matrix tr[data-matrix-row]")
    flagged = rows.to_h { |tr| [tr.at_css("td").text.squish, tr.at_css("[data-food-cost-warning]").present?] }
    expect(flagged).to eq("Single" => true, "Double" => true)
    sandwich.update!(base_price_cents: 10_000) # Single 33%, Double 63%
    rows = recipe_tab.css("#recipe-matrix tr[data-matrix-row]")
    expect(rows.to_h { |tr| [tr.at_css("td").text.squish, tr.at_css("[data-food-cost-warning]").present?] })
      .to eq("Single" => false, "Double" => true)
  end

  context "with Size and Spice switched on" do
    before { own_recipe(size, spice) }

    it "opens an automatic row with its full recipe and where it comes from" do
      doc = recipe_tab(open: [double.id, spicy.id].sort.join(","))
      panel = doc.at_css("[data-matrix-panel]")
      # Only what differs from the item recipe (Double adds 0.1 kg beef), like the row above it.
      expect(panel.css("[data-matrix-line]").map { |tr| tr["data-matrix-line"] }).to eq(["Beef"])
      expect(panel.at_css("[data-matrix-line='Beef'] [data-matrix-change]").text).to include("0.1")
      expect(panel.at_css("[data-matrix-show-all]")["href"]).to include("all=1")
      all = recipe_tab(open: [double.id, spicy.id].sort.join(","), all: 1).at_css("[data-matrix-panel]")
      expect(all.css("[data-matrix-line]").map { |tr| tr["data-matrix-line"] }).to eq(["Beef", "Bun", "Regular sauce"])
      expect(panel.at_css("[data-matrix-source]").text).to include("Double")
      expect(panel.at_css(%(form[action="#{admin_menu_item_combination_recipes_path(sandwich)}"] input[name="line[quantity]"]))).to be_present
      expect(doc.css("[data-matrix-panel]").size).to eq(1)
      expect(doc.css("[data-matrix-custom]")).to be_empty
    end

    it "saves an automatic row as its own recipe on its first change, then edits it in place" do
      post admin_menu_item_combination_recipes_path(sandwich),
        params: { modifier_ids: [spicy.id, double.id], line: { ingredient_id: bun.id, quantity: "2" } }
      recipe = sandwich.combination_recipes.sole
      expect(response).to redirect_to(admin_menu_item_path(sandwich, tab: "recipe", open: recipe.modifier_ids.join(",")))
      expect(recipe.lines.to_h { |l| [l.ingredient.name, l.quantity.to_d] })
        .to eq("Beef" => 0.2.to_d, "Bun" => 2, "Regular sauce" => 0.02.to_d)

      doc = recipe_tab(open: recipe.modifier_ids.join(","))
      expect(doc.css("[data-matrix-custom]").size).to eq(1)
      expect(doc.at_css("[data-matrix-drift]").text.squish).to eq(I18n.t("menu.recipe_matrix.differs_from_auto", count: 1, locale: :ar))
      expect(doc.at_css("[data-matrix-line='Bun'] [data-matrix-change]").text).to include("1")

      sauce_line = recipe.lines.find_by(ingredient: sauce)
      delete admin_menu_item_combination_recipe_line_path(sandwich, recipe, sauce_line)
      post admin_menu_item_combination_recipe_lines_path(sandwich, recipe),
        params: { line: { ingredient_id: hot_sauce.id, quantity: "0.04", unit: "kg" } }
      expect(response).to redirect_to(admin_menu_item_path(sandwich, tab: "recipe", open: recipe.modifier_ids.join(",")))

      expect(recipe.reload.lines.to_h { |l| [l.ingredient.name, l.quantity.to_d] })
        .to eq("Beef" => 0.2.to_d, "Bun" => 2, "Hot sauce" => 0.04.to_d)
      # The row shows what it uses beyond or short of the item recipe:
      # 0.2 beef vs 0.1, 2 buns vs 1, hot sauce added, the regular sauce gone.
      row = matrix_rows.find { |r| r.start_with?("Double Spicy") }
      expect(row).to include("+0.1", "Beef", "+1", "Bun", "+0.04", "Hot sauce", "-0.02", "Regular sauce")

      get edit_admin_menu_item_combination_recipe_path(sandwich, recipe)
      expect(response).to redirect_to(admin_menu_item_path(sandwich, tab: "recipe", open: recipe.modifier_ids.join(","), at: "recipe-matrix"))
    end

    it "leaves a line out of an automatic row, saving it as its own recipe" do
      post admin_menu_item_combination_recipes_path(sandwich),
        params: { modifier_ids: [single.id, spicy.id], remove_ingredient_id: sauce.id }
      recipe = sandwich.combination_recipes.sole
      expect(recipe.lines.map(&:ingredient)).to contain_exactly(meat, bun)
      doc = recipe_tab(open: recipe.modifier_ids.join(","))
      expect(doc.css("[data-matrix-removed]").map { |tr| tr.text.squish }).to eq(["Regular sauce #{I18n.t("menu.recipe_matrix.change_removed", locale: :ar)}"])
    end

    it "saves nothing when the first change is not valid" do
      post admin_menu_item_combination_recipes_path(sandwich),
        params: { modifier_ids: [single.id, spicy.id], line: { ingredient_id: bun.id, quantity: "0" } }
      expect(flash[:alert]).to be_present
      expect(sandwich.combination_recipes).to be_empty
    end

    it "copies another row and goes back to auto" do
      post admin_menu_item_combination_recipes_path(sandwich), params: { modifier_ids: [double.id, spicy.id] }
      source = sandwich.combination_recipes.sole
      source.lines.find_by(ingredient: sauce).update!(ingredient: hot_sauce, quantity: 0.04)
      post admin_menu_item_combination_recipes_path(sandwich), params: { modifier_ids: [single.id, spicy.id] }
      target = sandwich.combination_recipes.where.not(id: source.id).sole

      post copy_admin_menu_item_combination_recipe_path(sandwich, target), params: { source_id: source.id }
      expect(target.reload.lines.map(&:ingredient)).to contain_exactly(meat, bun, hot_sauce)

      delete admin_menu_item_combination_recipe_path(sandwich, target)
      expect(CombinationRecipe.exists?(target.id)).to be(false)
    end
  end
end
