# frozen_string_literal: true

require "rails_helper"

# Units redesign: the main unit is the smallest one, every other unit is
# "1 <unit> = N main units" with N >= 1, and stock reads as "83 bag + 4 pieces".
RSpec.describe "Ingredient units rule and mixed stock display", type: :model do
  let(:company) { Current.company }
  let(:category) { IngredientCategory.create!(name: "Bread", position: 1, company: company) }
  let(:bread) do
    Ingredient.create!(name: "Bun", ingredient_category: category, unit: "pieces",
      reorder_threshold: 0, cost_per_unit_cents: 0, quantity_on_hand: 0, company: company)
  end
  let(:bag) { Unit.create!(name: "bag of 12", company: company) }

  describe "N >= 1" do
    it "refuses a unit smaller than the main unit" do
      iu = bread.ingredient_units.build(unit: bag, base_units_per_unit: 0.0833, company: company)
      expect(iu).not_to be_valid
      expect(iu.errors.details[:base_units_per_unit]).to include(error: :smaller_than_main_unit)
    end

    it "accepts a pack of N main units" do
      expect(bread.ingredient_units.build(unit: bag, base_units_per_unit: 12, company: company)).to be_valid
    end

    it "keeps a legacy smaller row usable when its rate is not touched" do
      legacy = bread.ingredient_units.build(unit: bag, base_units_per_unit: 0.5, company: company)
      legacy.save!(validate: false)

      legacy.purchase_unit = true
      expect(legacy).to be_valid
      legacy.base_units_per_unit = 0.25
      expect(legacy).not_to be_valid
    end
  end

  describe "main unit lock" do
    it "allows changing the main unit while nothing is stored in it" do
      bread.unit = "ml"
      expect(bread).to be_valid
    end

    it "refuses once the ingredient has stock or history" do
      bread.update_columns(quantity_on_hand: 5)
      bread.reload.unit = "ml"
      expect(bread).not_to be_valid
      expect(bread.errors.details[:unit]).to include(error: :locked_after_use)
    end
  end

  describe "#split_quantity and format_stock" do
    def format_stock(...) = ApplicationController.helpers.format_stock(...)
    def ingredient_unit_label(...) = ApplicationController.helpers.ingredient_unit_label(...)

    before { bread.ingredient_units.create!(unit: bag, base_units_per_unit: 12, company: company) }

    it "splits into whole packs and the leftover" do
      expect(bread.reload.split_quantity(1000)).to eq([83, "bag of 12", 4])
      expect(bread.split_quantity(24)).to eq([2, "bag of 12", 0])
      expect(bread.split_quantity(-1000)).to eq([-83, "bag of 12", -4])
    end

    it "reads the way people count" do
      bread.reload
      expect(format_stock(bread, 1000)).to eq("83 bag of 12 + 4 #{ingredient_unit_label('pieces')}")
      expect(format_stock(bread, 24)).to eq("2 bag of 12")
      expect(format_stock(bread, 5)).to eq("5 #{ingredient_unit_label('pieces')}")
    end

    it "is plain when there is no pack" do
      plain = Ingredient.create!(name: "Salt", ingredient_category: category, unit: "g",
        reorder_threshold: 0, cost_per_unit_cents: 0, quantity_on_hand: 0, company: company)
      expect(format_stock(plain, 1250.5)).to eq("1,250.5 #{ingredient_unit_label('g')}")
    end

    it "uses the count unit as the pack when set" do
      box = Unit.create!(name: "box of 48", company: company)
      bread.ingredient_units.create!(unit: box, base_units_per_unit: 48, company: company)
      bread.reload.update!(count_unit: "bag of 12")
      expect(bread.split_quantity(100)).to eq([8, "bag of 12", 4])
      expect(bread.default_count_unit).to eq("bag of 12")
    end
  end

  describe "#split_into_units and format_stock with a carton, a bag and pieces" do
    def format_stock(...) = ApplicationController.helpers.format_stock(...)
    def pieces = ApplicationController.helpers.ingredient_unit_label("pieces")

    let(:carton) { Unit.create!(name: "carton", company: company) }

    before do
      bread.ingredient_units.create!(unit: carton, base_units_per_unit: 372, company: company)
      bread.ingredient_units.create!(unit: bag, base_units_per_unit: 31, company: company)
      bread.reload.update!(count_unit: "carton")
    end

    def carton_row = bread.ingredient_units.detect { |iu| iu.unit == "carton" }

    it "counts the leftover after cartons in bags, then pieces" do
      expect(bread.split_into_units(2830, carton_row)).to eq([[7, "carton"], [7, "bag of 12"], [9, "pieces"]])
      expect(format_stock(bread, 2830)).to eq("7 carton + 7 bag of 12 + 9 #{pieces}")
    end

    it "leaves out empty steps" do
      expect(format_stock(bread, 1147)).to eq("3 carton + 1 bag of 12")
      expect(format_stock(bread, 744 + 9)).to eq("2 carton + 9 #{pieces}")
      expect(format_stock(bread, 226)).to eq("7 bag of 12 + 9 #{pieces}")
      expect(format_stock(bread, 9)).to eq("9 #{pieces}")
      expect(format_stock(bread, 0)).to eq("0 carton")
    end

    it "keeps the sign on the first part only, and brackets a negative figure in text" do
      expect(bread.split_into_units(-2830, carton_row)).to eq([[-7, "carton"], [7, "bag of 12"], [9, "pieces"]])
      expect(format_stock(bread, -226)).to eq("-(7 bag of 12 + 9 #{pieces})")
      expect(format_stock(bread, -9)).to eq("-9 #{pieces}")
    end

    it "starts below the bag when the bag is the count unit" do
      bread.update!(count_unit: "bag of 12")
      expect(format_stock(bread, 2830)).to eq("91 bag of 12 + 9 #{pieces}")
    end
  end

  describe "#default_count_unit (the unit new invoice, transfer and count lines start in)" do
    it "is the main unit when no count unit is set, even with a purchase unit" do
      bread.ingredient_units.create!(unit: bag, base_units_per_unit: 12, purchase_unit: true, company: company)
      expect(bread.reload.default_count_unit).to eq("pieces")
      expect(bread.units_starting_with(bread.default_count_unit).first).to eq("pieces")
    end

    it "is the count unit when one is set" do
      bread.ingredient_units.create!(unit: bag, base_units_per_unit: 12, company: company)
      bread.reload.update!(count_unit: "bag of 12")
      expect(bread.default_count_unit).to eq("bag of 12")
      expect(bread.units_starting_with(bread.default_count_unit)).to eq(["bag of 12", "pieces"])
    end
  end

  it "keeps exact stock over many sales of one main unit" do
    bread.ingredient_units.create!(unit: bag, base_units_per_unit: 12, company: company)
    total = Array.new(10_000) { bread.to_base(1, "pieces") }.sum
    expect(total).to eq(10_000)
    expect(bread.reload.split_quantity(total)).to eq([833, "bag of 12", 4])
  end
end
