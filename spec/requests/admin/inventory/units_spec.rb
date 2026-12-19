# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Admin::Inventory::Units", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { create(:company) }
  let(:owner) { create(:user, :owner, company: company) }

  before do
    Current.company = company
    sign_in owner
  end

  it "lists units including the seeded built-ins" do
    get admin_inventory_units_path
    expect(response).to have_http_status(:ok)
    expect(response.body).to include("gallons")
  end

  it "creates a custom unit" do
    expect do
      post admin_inventory_units_path, params: { unit: { name: "20kg sack" } }
    end.to change(company.units, :count).by(1)
    expect(company.units.find_by(name: "20kg sack").system).to be(false)
  end

  it "removes any unused unit, built-in or custom" do
    custom = company.units.create!(name: "tin")
    expect { delete admin_inventory_unit_path(custom) }.to change(company.units, :count).by(-1)

    builtin = company.units.find_by(name: "gallons")
    expect { delete admin_inventory_unit_path(builtin) }.to change(company.units, :count).by(-1)
  end

  it "refuses to delete a custom unit that an ingredient uses" do
    company.units.create!(name: "tin")
    category = IngredientCategory.create!(name: "Oils", position: 1, company: company)
    Ingredient.create!(name: "Ghee", ingredient_category: category, unit: "tin",
      reorder_threshold: 1, cost_per_unit_cents: 0, quantity_on_hand: 0, company: company)

    tin = company.units.find_by(name: "tin")
    expect { delete admin_inventory_unit_path(tin) }.not_to change(company.units, :count)
    expect(flash[:alert]).to be_present
  end

  it "renames a built-in unit (references are by id, so nothing orphans)" do
    builtin = company.units.find_by(name: "kg")
    patch admin_inventory_unit_path(builtin), params: { unit: { name: "kilos" } }
    expect(builtin.reload.name).to eq("kilos")
    expect(builtin.system).to be(true)
  end

  describe "the unit's page" do
    let(:kg) { company.units.find_by!(name: "kg") }
    let(:packs) { company.units.find_by!(name: "packs") }
    let(:beef) { create(:ingredient, company: company, name: "Beef", unit: "kg") }
    let(:burger) { create(:menu_item, company: company, name: "Burger") }
    let(:size) { ModifierGroup.create!(company: company, name: "Size") }
    let(:double) { size.modifiers.create!(company: company, name: "Double") }

    def open_tab(unit, tab)
      get admin_inventory_unit_path(unit, tab: tab),
        headers: { "Turbo-Frame" => Admin::Inventory::UnitsController::TAB_FRAME }
      expect(response).to have_http_status(:ok)
      Nokogiri::HTML(response.body).at_css("[data-unit-usage=#{tab}]")&.text.to_s.squish
    end

    before { beef.ingredient_units.create!(company: company, unit: "packs", base_units_per_unit: 12) }

    it "is linked from the list and opens" do
      get admin_inventory_units_path
      expect(response.body).to include(admin_inventory_unit_path(kg))
      get admin_inventory_unit_path(kg)
      expect(response).to have_http_status(:ok)
    end

    it "lists ingredients by how they use the unit, with the conversion" do
      expect(open_tab(kg, "ingredients")).to include("Beef", I18n.t("inventory.units.show.main"))
      expect(open_tab(packs, "ingredients")).to include("Beef", "12")
    end

    it "lists recipes, reading a line with no unit as the ingredient's main unit" do
      Recipe.create!(menu_item: burger, ingredient: beef, quantity_used: 0.2)
      ModifierRecipe.create!(company: company, modifier: double, ingredient: beef, quantity: 1, unit: "packs")
      CombinationRecipe.create!(company: company, menu_item: burger, modifier_ids: [double.id])
        .lines.create!(company: company, ingredient: beef, quantity: 0.4, unit: "kg")

      expect(open_tab(kg, "recipes")).to include("Burger", "Beef", "0.2")
      expect(open_tab(kg, "combinations")).to include("Burger", "Double", "0.4")
      expect(open_tab(packs, "modifiers")).to include("Double", "Beef")
      expect(open_tab(packs, "recipes")).to be_empty # no tab: falls back to ingredients
    end

    it "lists manufacturing templates by what they make and take in the unit" do
      mince = create(:ingredient, company: company, name: "Mince", unit: "g")
      template = ManufacturingTemplate.new(company: company, name: "Mincing", output_ingredient: mince, yield_quantity: 900)
      template.manufacturing_template_lines.build(ingredient: beef, quantity_used: 1)
      template.save!

      text = open_tab(kg, "templates")
      expect(text).to include("Mincing", "Beef")
      expect(text).not_to include("Mince ")
    end

    it "counts documents with a line in the unit, and only typed adjustments" do
      transfer = create(:stock_transfer, company: company)
      create(:stock_transfer_line, stock_transfer: transfer, ingredient: beef, unit: "packs")
      location = create(:location, company: company)
      [nil, "packs"].each do |unit|
        StockAdjustment.create!(ingredient: beef, user: owner, location: location, quantity_delta: 12,
          unit: unit, adjustment_type: "delivery", reason_notes: "x")
      end

      documents = Inventory::UnitUsage.new(packs).documents(%i[stock_transfers stock_adjustments]).to_h { |d| [d.key, d.count] }
      expect(documents).to eq(stock_transfers: 1, stock_adjustments: 1)
      keys = Inventory::UnitUsage::DOCUMENTS.keys + [:stock_adjustments]
      expect(Inventory::UnitUsage.new(kg).documents(keys)).to eq([])
      expect(open_tab(packs, "documents")).to include(I18n.t("inventory.units.show.documents.stock_transfers"))
    end

    it "does not show another company's unit" do
      other = create(:company).units.first || Unit.unscoped.create!(company: create(:company), name: "other")
      Current.company = company
      get admin_inventory_unit_path(other)
      expect(response).to have_http_status(:not_found)
    end
  end

  it "knows every column that points at a unit" do
    connection = ActiveRecord::Base.connection
    columns = connection.tables.flat_map do |table|
      connection.columns(table).select { |c| c.name.match?(/(\A|_)unit_id\z/) }.map { |c| [table, c.name.to_sym] }
    end
    known = Inventory::UnitUsage::REFERENCES.flat_map { |model, cols| cols.map { |c| [model.constantize.table_name, c] } }
    expect(known).to match_array(columns)
  end
end
