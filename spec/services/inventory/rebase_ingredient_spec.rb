# frozen_string_literal: true

require "rails_helper"

# Bread stocked by the bag of 12, as SAQR had it: a sandwich used 0.0833 bag.
# Rebasing to the piece must keep every figure's meaning and the stock value.
RSpec.describe Inventory::RebaseIngredient do
  let(:company) { Current.company }
  let(:branch) { create(:location) }
  let(:user) { create(:user, company: Current.company) }
  let(:bag) { Unit.create!(name: "bag of 12", company: company) }
  let(:piece) { Unit.find_by!(company: company, name: "pieces") }
  let(:carton) { Unit.create!(name: "carton of 10 bags", company: company) }

  let(:bread) do
    create(:ingredient, unit: bag, quantity_on_hand: 0, reorder_threshold: 2, max_quantity: 10,
      cost_per_unit_cents: 11_000)
  end

  before do
    # The legacy "smaller than main" row, written before the N >= 1 rule.
    IngredientUnit.new(ingredient: bread, unit: piece, base_units_per_unit: 0.0833, company: company).save!(validate: false)
    bread.ingredient_units.create!(unit: carton, base_units_per_unit: 10, purchase_unit: true, company: company)
    bread.ingredient_locations.create!(location: branch, quantity_on_hand: 0, reorder_threshold: 1, max_quantity: 5)
    StockAdjustment.create!(ingredient: bread, location: branch, quantity_delta: 5, adjustment_type: "manual_add", user: user,
      unit_cost_cents: 11_000, batch_cost_per_unit_cents: 11_000, maintain_batches: true)
  end

  def rebase!(**opts)
    described_class.call(ingredient: bread, new_unit: piece, per_old_unit: 12, **opts)
  end

  it "moves the main unit and rewrites every unit as 1 X = N pieces" do
    rebase!
    bread.reload

    expect(bread.unit).to eq("pieces")
    factors = bread.ingredient_units.to_h { |iu| [iu.unit, iu.base_units_per_unit.to_d] }
    expect(factors).to eq("bag of 12" => 12, "carton of 10 bags" => 120)
    expect(bread.ingredient_units.find_by(unit_id: carton.id)).to be_purchase_unit
  end

  describe "count unit" do
    it "becomes the old main unit when it was blank, so counting stays in bags" do
      rebase!
      expect(bread.reload.count_unit).to eq("bag of 12")
      expect(bread.default_count_unit).to eq("bag of 12")
      expect(bread).to be_valid
    end

    it "keeps a count unit that was another alternate" do
      bread.update_columns(count_unit_id: carton.id)
      rebase!
      expect(bread.reload.count_unit).to eq("carton of 10 bags")
    end

    it "goes blank when the count unit becomes the main unit" do
      bread.update_columns(count_unit_id: piece.id)
      rebase!
      expect(bread.reload.count_unit_id).to be_nil
    end
  end

  it "multiplies stock and divides cost, keeping the value" do
    value_before = bread.stock_batches.sum("quantity_remaining * cost_per_unit_cents")
    rebase!
    bread.reload

    expect(bread.quantity_on_hand).to eq(60)
    expect([bread.reorder_threshold, bread.max_quantity]).to eq([24, 120])
    il = bread.ingredient_locations.find_by!(location: branch)
    expect([il.quantity_on_hand, il.reorder_threshold, il.max_quantity]).to eq([60, 12, 60])
    expect(bread.cost_per_unit_cents).to eq(BigDecimal("916.6666666667"))

    batch = bread.stock_batches.sole
    expect([batch.quantity_received, batch.quantity_remaining]).to eq([60, 60])
    expect(bread.stock_batches.sum("quantity_remaining * cost_per_unit_cents")).to be_within(1).of(value_before)

    adjustment = StockAdjustment.find_by!(ingredient: bread)
    expect([adjustment.quantity_delta, adjustment.balance_after]).to eq([60, 60])
    expect(adjustment.unit_cost_cents).to eq(BigDecimal("916.6666666667"))
  end

  # Left in the old unit, the next receipt would blend a per-bag average with a
  # per-piece price and write the result into the ingredient's cost.
  it "divides the running average too, so the next receipt blends like with like" do
    CompanySetting.current_or_initialize.update!(ingredient_cost_from_average: true)
    bread.update_columns(average_cost_cents: 11_000)
    rebase!
    expect(bread.reload.average_cost_cents).to eq(BigDecimal("916.6666666667"))

    Inventory::RunningAverageCost.record!(ingredient: bread, quantity: 60, value_cents: 60 * 1_000)
    expect(bread.reload.cost_per_unit_cents).to be_within(0.001).of(958.333)
  end

  it "leaves an ingredient with no running average without one" do
    rebase!
    expect(bread.reload.average_cost_cents).to be_nil
  end

  it "rewrites recipes into pieces, snapping the old 0.0833 bag to 1 piece" do
    in_bags = Recipe.create!(menu_item: create(:menu_item), ingredient: bread, quantity_used: 0.0833, unit: bag)
    in_pieces = Recipe.create!(menu_item: create(:menu_item), ingredient: bread, quantity_used: 2, unit: piece)
    group = ModifierGroup.create!(name: "Size", company: company)
    double = Modifier.create!(modifier_group: group, name: "Double", company: company)
    blank_unit = ModifierRecipe.create!(modifier: double, ingredient: bread, quantity: 0.5)

    result = rebase!

    expect([in_bags.reload.quantity_used, in_bags.unit]).to eq([1, "pieces"])
    expect([in_pieces.reload.quantity_used, in_pieces.unit]).to eq([2, "pieces"])
    expect([blank_unit.reload.quantity, blank_unit.unit]).to eq([6, "pieces"])
    expect(result.snaps.map { |s| s[:id] }).to eq([in_bags.id])
  end

  it "writes the old main unit into document lines that left it blank, so they keep their meaning" do
    line = StockTakeItem.new(ingredient: bread, expected_quantity: 5, counted_quantity: 4, variance: -1,
      stock_take: StockTake.create!(location: branch, company: company, user: user, status: "completed"))
    line.save!(validate: false)

    rebase!
    line.reload

    expect(line.counted_unit).to eq("bag of 12")
    expect(line.counted_quantity).to eq(4)
    expect([line.expected_quantity, line.variance]).to eq([60, -12])
    expect(line.base_counted_quantity).to eq(48)
  end

  it "divides supplier prices per main unit" do
    supplier = Supplier.create!(name: "Bakery", company: company)
    link = SupplierIngredient.create!(supplier: supplier, ingredient: bread, price_cents: 12_000)

    rebase!
    expect(link.reload.price_cents).to eq(1_000)
  end

  it "records the change in the ingredient's history" do
    rebase!
    audit = bread.reload.audits.find_by!(action: "main_unit_changed")
    expect(audit.audited_changes).to include("from" => "bag of 12", "to" => "pieces", "per_old_unit" => "12.0")
  end

  it "refuses a new main unit that leaves a smaller unit behind, saving nothing" do
    gram = Unit.find_by!(company: company, name: "g")
    IngredientUnit.new(ingredient: bread, unit: gram, base_units_per_unit: 0.002, company: company).save!(validate: false)

    expect { rebase! }.to raise_error(described_class::Error)
    expect(bread.reload.unit).to eq("bag of 12")
    expect(bread.quantity_on_hand).to eq(5)
  end

  it "refuses the current main unit or a factor below 1" do
    expect { described_class.call(ingredient: bread, new_unit: bag, per_old_unit: 12) }.to raise_error(described_class::Error)
    expect { described_class.call(ingredient: bread, new_unit: piece, per_old_unit: 0.5) }.to raise_error(described_class::Error)
  end

  it "deducts whole pieces after the move, with nothing lost over many sales" do
    rebase!
    menu_item = create(:menu_item)
    Recipe.create!(menu_item: menu_item, ingredient: bread.reload, quantity_used: 1, unit: piece)
    order = create(:order, location: branch, user: user)
    create(:order_item, order: order, menu_item: menu_item, quantity: 59)

    Inventory::DeductStockService.new(order).call

    expect(bread.ingredient_locations.find_by!(location: branch).quantity_on_hand).to eq(1)
  end
end
