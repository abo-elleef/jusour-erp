# frozen_string_literal: true

require "rails_helper"

# The list's cost column restates the cost in every unit the ingredient has,
# biggest pack first (dearest to cheapest), so a pack's price can be read
# without opening it. Every row looks the same, the count unit's included.
RSpec.describe "Alternate units on the ingredients list", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { create(:company) }
  let(:owner) { create(:user, :owner, company: company) }
  let(:category) { create(:ingredient_category, company: company) }

  before { Current.company = company }

  let!(:oil) do
    ingredient = create(:ingredient, company: company, ingredient_category: category, name: "Oil", unit: "ml",
                                     cost_per_unit_cents: 2)
    ingredient.ingredient_units.create!(unit: "gallons", base_units_per_unit: 3785, purchase_unit: true, company: company)
    ingredient
  end

  before { sign_in owner }

  def cost_rows(name)
    row = Nokogiri::HTML(response.body).css("table tbody tr").find { |tr| tr.text.include?(name) }
    row.css("ul li").map { |li| li.text.squish }
  end

  def label(unit) = ApplicationController.helpers.ingredient_unit_label(unit)
  def amount(cents) = ApplicationController.helpers.format_amount(cents)

  it "shows the cost in every unit, biggest pack first, down to the main unit" do
    get admin_inventory_ingredients_path

    expect(response).to have_http_status(:ok)
    expect(cost_rows("Oil")).to eq(["#{amount(7570)} / #{label("gallons")}", "#{amount(2)} / #{label("ml")}"])
  end

  it "keeps the biggest pack first when the count unit is a smaller one, every row styled alike" do
    oil.ingredient_units.create!(unit: "liters", base_units_per_unit: 1000, company: company)
    oil.update!(count_unit: "liters")
    get admin_inventory_ingredients_path

    expect(cost_rows("Oil")).to eq(["#{amount(7570)} / #{label("gallons")}", "#{amount(2000)} / #{label("liters")}",
                                    "#{amount(2)} / #{label("ml")}"])
    row = Nokogiri::HTML(response.body).css("table tbody tr").find { |tr| tr.text.include?("Oil") }
    expect(row.css("ul li").map { |li| li["class"].squish }.uniq).to eq(["contents font-semibold text-gray-900"])
  end

  describe "the count unit column" do
    def count_units
      Nokogiri::HTML(response.body).css("table tbody tr").to_h do |tr|
        [tr.at_css("a").text.squish, tr.at_css("[data-role='count-unit']").text.squish]
      end
    end

    before do
      create(:ingredient, company: company, ingredient_category: category, name: "Apples", unit: "kg")
    end

    it "shows the chosen count unit, and the main unit when none is chosen" do
      oil.update!(count_unit: "gallons")
      get admin_inventory_ingredients_path

      expect(count_units).to eq("Oil" => label("gallons"), "Apples" => label("kg"))
    end

    it "sorts by the unit shown, both ways" do
      oil.update!(count_unit: "gallons")

      get admin_inventory_ingredients_path(sort: "count_unit")
      expect(count_units.keys).to eq(%w[Oil Apples])

      get admin_inventory_ingredients_path(sort: "count_unit", dir: "desc")
      expect(count_units.keys).to eq(%w[Apples Oil])
    end

    it "shows a dash for a service and sorts it last both ways" do
      service = create(:ingredient, company: company, ingredient_category: category, name: "Delivery", unit: "kg")
      service.update_columns(item_type: "service")

      %w[asc desc].each do |dir|
        get admin_inventory_ingredients_path(sort: "count_unit", dir: dir)
        expect(count_units.to_a.last).to eq(["Delivery", "—"])
      end
    end
  end

  it "says nothing about the review while every rate adds up" do
    get setup_issues_admin_inventory_ingredients_path

    expect(response.body).not_to include(I18n.t("inventory.ingredients.index.conversion_checks_action"))
  end

  describe "when a rate disagrees with the units it converts between" do
    let!(:mushrooms) do
      ingredient = create(:ingredient, company: company, ingredient_category: category, name: "Mushrooms", unit: "kg")
      ingredient.ingredient_units.create!(unit: "g", base_units_per_unit: 430, company: company)
      ingredient
    end

    it "loads the setup issues after the list rather than with it" do
      get admin_inventory_ingredients_path

      expect(response.body).not_to include(I18n.t("inventory.ingredients.index.conversion_checks", count: 1))
      expect(response.body).to include(setup_issues_admin_inventory_ingredients_path)
    end

    it "points at the review, filtered to the rates that need one" do
      get setup_issues_admin_inventory_ingredients_path

      expect(response.body).to include(I18n.t("inventory.ingredients.index.conversion_checks", count: 1))
      expect(response.body).to include(admin_inventory_unit_conversions_path(flag: "check"))
    end

    it "counts the inactive ones too when the list is showing them" do
      mushrooms.update!(active: false)

      get setup_issues_admin_inventory_ingredients_path
      expect(response.body).not_to include(I18n.t("inventory.ingredients.index.conversion_checks_action"))

      get setup_issues_admin_inventory_ingredients_path(status: "all")
      expect(response.body).to include(I18n.t("inventory.ingredients.index.conversion_checks", count: 1))
    end
  end

  it "loads the units for the whole page rather than per row" do
    Array.new(3) do |i|
      other = create(:ingredient, company: company, ingredient_category: category, name: "Spice #{i}", unit: "kg")
      other.ingredient_units.new(unit: "g", base_units_per_unit: 0.001, company: company).tap { |iu| iu.save!(validate: false) } # legacy: smaller than the main unit
      other.ingredient_units.create!(unit: Unit.find_or_create_by!(name: "sack", company: company), base_units_per_unit: 25, company: company)
      other.reload.update_columns(count_unit_id: Unit.find_by!(name: "sack", company: company).id)
    end

    queries = Hash.new { |h, k| h[k] = [] }
    subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") do |*, payload|
      sql = payload[:sql]
      queries[:conversions] << sql if sql.include?("ingredient_units")
      queries[:units] << sql if sql.match?(/FROM "units"/)
    end
    get admin_inventory_ingredients_path
    ActiveSupport::Notifications.unsubscribe(subscriber)

    # One load for the rows on the page — never per row. The conversion review
    # and units setup checks load separately (setup_issues), after the list.
    expect(queries[:conversions].size).to eq(1)
    # The units they convert to, and each row's count unit (the cost column
    # leads with it), are preloaded, not fetched one row at a time.
    expect(queries[:units].size).to be <= 3
  end
end
