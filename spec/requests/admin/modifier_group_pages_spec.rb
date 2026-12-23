# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Admin modifier group pages", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { Current.company }
  let(:owner) { create(:user, :owner, company: company, wages_account_code: 2501) }
  let(:group) { ModifierGroup.create!(company: company, name: "Size") }
  let!(:single) { group.modifiers.create!(name: "Single") }
  let!(:double) { group.modifiers.create!(name: "Double", price_adjustment_cents: 5_000) }
  let(:burger) { create(:menu_item, company: company, name: "Burger") }
  let(:frame) { { "Turbo-Frame" => Admin::ModifierGroupsController::TAB_FRAME } }

  before { sign_in owner }

  def doc = Nokogiri::HTML(response.body)
  def table_names = doc.css("[data-testid=modifier-groups-table] tbody tr").map { |row| row.at_css("a").text }

  describe "the list" do
    let!(:sauce) { ModifierGroup.create!(company: company, name: "Sauce", public_name: "Dip", choice_type: "multi", max_selections: 2) }

    before { MenuItemModifierGroup.create!(menu_item: burger, modifier_group: group) }

    it "shows each group's options with their prices, how it is picked and its public name" do
      get admin_modifier_groups_path
      body = doc.text.squish
      expect(body).to match(/Single · Double \W*\+50\.00/)
      expect(body).to include(I18n.t("menu.modifier_groups.types.multi_up_to", count: 2), I18n.t("menu.modifier_groups.types.single"), "Dip")
    end

    it "finds a group by one of its options" do
      get admin_modifier_groups_path(search: "doub")
      expect(table_names).to eq(["Size"])
    end

    it "filters by type and by groups on no item" do
      get admin_modifier_groups_path(type: "multi")
      expect(table_names).to eq(["Sauce"])
      get admin_modifier_groups_path(tab: "unused")
      expect(table_names).to eq(["Sauce"])
    end

    it "sorts, and can only be dragged when it is whole and in its own order" do
      get admin_modifier_groups_path
      expect(doc.at_css("[data-controller=sortable-list]")).to be_present
      get admin_modifier_groups_path(sort: "items", dir: "desc")
      expect(table_names).to eq(%w[Size Sauce])
      expect(doc.at_css("[data-controller=sortable-list]")).to be_nil
    end

    it "offers delete only for a group that can be deleted" do
      get admin_modifier_groups_path
      deletes = doc.css("form[action^='#{admin_modifier_groups_path}/']").map { |form| form["action"] }
      expect(deletes).to eq([admin_modifier_group_path(sauce)])
    end

    it "gives the dragged order to the items, so the POS follows it" do
      MenuItemModifierGroup.create!(menu_item: burger, modifier_group: sauce, position: 1)
      patch reorder_admin_modifier_groups_path, params: { positions: { sauce.id => 0, group.id => 1 } }, as: :json

      expect(response).to have_http_status(:ok)
      expect(ModifierGroup.ordered.map(&:name)).to eq(%w[Sauce Size])
      expect(MenuItem.find(burger.id).modifier_groups.map(&:name)).to eq(%w[Sauce Size])
    end
  end

  describe "the Options tab" do
    def save(*rows)
      patch admin_modifier_group_path(group), headers: frame, params: {
        section: "options", modifier_group: { modifiers_attributes: rows.each_with_index.to_h { |row, i| [i.to_s, row] } }
      }
    end

    it "saves names and prices together and adds the new row" do
      save({ id: single.id, name: "One" }, { id: double.id, name: "Double", price_adjustment_pounds: "62.5" },
           { name: "Triple", price_adjustment_pounds: "100" })

      expect(response).to redirect_to(admin_modifier_group_path(group))
      expect(group.reload.modifiers.map { |m| [m.name, m.price_adjustment_cents] })
        .to contain_exactly(["One", 0], ["Double", 6_250], ["Triple", 10_000])
    end

    it "ignores an empty new row but refuses an emptied name" do
      save({ id: double.id, name: "Double" }, { name: "", price_adjustment_pounds: "0" })
      expect(group.reload.modifiers.size).to eq(2)

      save({ id: double.id, name: "" })
      expect(response).to have_http_status(:unprocessable_entity)
      expect(doc.at_css("[role=alert]")).to be_present
      expect(double.reload.name).to eq("Double")
    end

    it "saves the dragged order and puts a new option last" do
      patch reorder_admin_modifier_group_modifiers_path(group), params: { positions: { double.id => 0, single.id => 1 } }, as: :json
      expect(group.reload.modifiers.map(&:name)).to eq(%w[Double Single])

      group.modifiers.create!(name: "Triple")
      expect(group.reload.modifiers.map(&:name)).to eq(%w[Double Single Triple])
    end

    it "shows each option's recipe and its cost" do
      beef = create(:ingredient, company: company, name: "Beef", unit: "kg", cost_per_unit_cents: 30_000)
      ModifierRecipe.create!(modifier: double, ingredient: beef, quantity: 0.1, unit: "kg")
      get admin_modifier_group_path(group)
      expect(doc.at_css("[data-testid=modifier-options]").text.squish).to match(/\+0\.1.*Beef.*30\.00/)
    end
  end

  describe "the option's own page" do
    it "shows the error instead of failing when the name is empty" do
      patch admin_modifier_group_modifier_path(group, double), params: { modifier: { name: "" } }
      expect(response).to have_http_status(:unprocessable_entity)
      expect(doc.at_css("[role=alert]")).to be_present
    end

    it "takes an empty price as no extra charge" do
      patch admin_modifier_group_modifier_path(group, double), params: { modifier: { price_adjustment_pounds: "" } }
      expect(double.reload.price_adjustment_cents).to eq(0)
    end
  end

  describe "changing how a used group is picked" do
    let!(:link) { MenuItemModifierGroup.create!(menu_item: burger, modifier_group: group) }

    it "asks for each item's piece count before splitting" do
      patch admin_modifier_group_path(group), params: { modifier_group: { choice_type: "split" } }
      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.body).to include("Burger")
      expect(group.reload).not_to be_split

      patch admin_modifier_group_path(group), params: { modifier_group: { choice_type: "split", split_counts: { burger.id => "12" } } }
      expect(group.reload).to be_split
      expect(link.reload.split_count).to eq(12)
    end

    it "refuses a count that is not a whole number" do
      patch admin_modifier_group_path(group), params: { modifier_group: { choice_type: "split", split_counts: { burger.id => "2.5" } } }
      expect(response).to have_http_status(:unprocessable_entity)
    end

    it "refuses while an item has its own recipe per choice" do
      link.update!(recipe_matrix: true)
      %w[split multi].each do |type|
        patch admin_modifier_group_path(group), params: { modifier_group: { choice_type: type, split_counts: { burger.id => "12" } } }
        expect(response).to have_http_status(:unprocessable_entity)
      end
      expect(group.reload.choice_type).to eq("single")
    end

    it "still saves other changes" do
      patch admin_modifier_group_path(group), params: { modifier_group: { name: "Sizes", choice_type: "single", split_counts: { burger.id => "" } } }
      expect(group.reload.name).to eq("Sizes")
    end
  end

  describe "the Menu items tab" do
    it "adds an item in the groups' order, and takes it off" do
      group.update!(position: 1)
      first = ModifierGroup.create!(company: company, name: "Spice", position: 0)
      post admin_modifier_group_menu_items_path(group), params: { menu_item_id: burger.id }
      post admin_modifier_group_menu_items_path(first), params: { menu_item_id: burger.id }
      expect(MenuItem.find(burger.id).modifier_groups.map(&:name)).to eq(%w[Spice Size])

      get admin_modifier_group_path(group, tab: "items")
      expect(doc.at_css("[data-testid=modifier-items]").text).to include("Burger")

      delete admin_modifier_group_menu_item_path(group, burger)
      expect(MenuItem.find(burger.id).modifier_groups).to eq([first])
    end

    it "needs a piece count for a split group, and changes it in place" do
      group.update!(choice_type: "split")
      post admin_modifier_group_menu_items_path(group), params: { menu_item_id: burger.id }
      expect(group.menu_items).to be_empty

      post admin_modifier_group_menu_items_path(group), params: { menu_item_id: burger.id, split_count: "8" }
      patch admin_modifier_group_menu_item_path(group, burger), params: { split_count: "12" }
      expect(group.menu_item_modifier_groups.sole.split_count).to eq(12)
    end
  end

  it "keeps the history of the group, its options and their recipes, deleted ones too" do
    beef = create(:ingredient, company: company, name: "Beef", unit: "kg")
    double.update!(price_adjustment_cents: 6_000)
    triple = group.modifiers.create!(name: "Triple")
    ModifierRecipe.create!(modifier: triple, ingredient: beef, quantity: 0.2, unit: "kg")
    triple.destroy!
    group.update!(name: "Sizes")

    get admin_modifier_group_path(group, tab: "history")
    body = doc.text.squish
    expect(body).to include("50.00", "60.00", "Triple", "Beef", "Sizes")
  end

  it "renders every tab whole and inside its frame" do
    MenuItemModifierGroup.create!(menu_item: burger, modifier_group: group)
    Admin::ModifierGroupsController::TABS.each do |tab|
      get admin_modifier_group_path(group, tab: tab)
      expect(response).to have_http_status(:ok)
      get admin_modifier_group_path(group, tab: tab), headers: frame
      expect(response).to have_http_status(:ok)
      expect(doc.at_css("turbo-frame##{Admin::ModifierGroupsController::TAB_FRAME}")).to be_present
      expect(response.body).not_to include("translation missing", "translation_missing")
    end
  end
end
