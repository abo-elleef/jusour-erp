# frozen_string_literal: true

require "rails_helper"

RSpec.describe Inventory::BatchPriceCheck do
  let(:company) { Current.company }
  let(:category) { IngredientCategory.create!(name: "Prep", position: 1, company: company) }
  let(:kitchen) { create(:location, :central_kitchen, company: company) }
  let(:branch) { create(:location, company: company) }

  def ingredient(name)
    Ingredient.create!(name: name, ingredient_category: category, unit: "kg",
      cost_per_unit_cents: 100, quantity_on_hand: 0, company: company)
  end

  def batch(ing, qty:, cost:, loc: kitchen, remaining: qty)
    StockBatch.create!(ingredient: ing, location: loc, quantity_received: qty,
      quantity_remaining: remaining, cost_per_unit_cents: cost, received_on: Date.current)
  end

  let(:flour) { ingredient("Flour") }
  let(:sugar) { ingredient("Sugar") }
  let(:invoice) { instance_double(VendorInvoice, invoice_number: "VI-1") }

  # Flour was last bought at 100 per kg; sugar was never on an invoice.
  before do
    allow(Inventory::IngredientLastInvoiceCost).to receive(:batch_call) do |ingredients|
      ingredients.index_with do |ing|
        Inventory::IngredientLastInvoiceCost::Result.new(unit_cost_cents: 100, invoice: invoice, invoice_count: 1) if ing == flour
      end
    end
  end

  it "flags zero and far-off prices, and leaves believable ones alone" do
    zero = batch(flour, qty: 10, cost: 0)
    far = batch(flour, qty: 5, cost: 400)
    batch(flour, qty: 5, cost: 120)
    batch(flour, qty: 5, cost: 1, remaining: 0) # used up: cannot move the average

    row = described_class.new.rows.sole
    expect(row.problems.map { |p| [p.batch, p.kinds] }).to contain_exactly([zero, %w[zero_price]], [far, %w[far_off]])
    expect(described_class.new.counts).to eq("zero_price" => 1, "far_off" => 1)
  end

  it "leaves out inactive ingredients, from the list and the counts" do
    batch(flour, qty: 10, cost: 0)
    batch(sugar, qty: 10, cost: 0)
    sugar.update!(active: false)

    check = described_class.new
    expect(check.rows.map(&:ingredient)).to eq([flour])
    expect(check.counts).to eq("zero_price" => 1)
  end

  it "works out the starting average before and after the fixes" do
    batch(flour, qty: 10, cost: 0)
    batch(flour, qty: 10, cost: 100)

    row = described_class.new.rows.sole
    expect(row.shelf_average_cents).to eq(50)
    expect(row.fixed_average_cents).to eq(100)
  end

  it "compares an ingredient never invoiced with the median of its batches, with no fix" do
    batch(sugar, qty: 5, cost: 200)
    batch(sugar, qty: 5, cost: 210)
    far = batch(sugar, qty: 5, cost: 2000)

    row = described_class.new.rows.sole
    expect(row.reference_cents).to eq(210)
    expect(row.problems.map(&:batch)).to eq([far])
    expect(row.fixable_problems).to be_empty
    expect(described_class.fix!(ingredient: sugar)).to be_empty
    expect(far.reload.cost_per_unit_cents).to eq(2000)
  end

  describe "an ingredient never bought on an invoice" do
    it "gives a zero-priced batch the usual price of its other batches" do
      zero = batch(sugar, qty: 10, cost: 0)
      batch(sugar, qty: 5, cost: 200)
      batch(sugar, qty: 5, cost: 210)
      batch(sugar, qty: 5, cost: 230)

      problem = described_class.new.rows.sole.problems.sole
      expect([problem.fix_cents, problem.fix_source]).to eq([210, "usual_batch"])

      described_class.fix!(ingredient: sugar)
      expect(zero.reload.cost_per_unit_cents).to eq(210)
    end

    it "takes the usual price over every branch, whatever the filter" do
      batch(sugar, qty: 10, cost: 0, loc: branch)
      batch(sugar, qty: 5, cost: 200, loc: branch)
      batch(sugar, qty: 5, cost: 300, loc: kitchen)
      batch(sugar, qty: 5, cost: 300, loc: kitchen)

      problem = described_class.new(location_id: branch.id).rows.sole.problems.sole
      expect(problem.fix_cents).to eq(300)
    end

    it "falls back to the typed cost when no batch has a price yet" do
      zero = batch(sugar, qty: 10, cost: 0) # sugar is typed at 100

      problem = described_class.new.rows.sole.problems.sole
      expect([problem.fix_cents, problem.fix_source]).to eq([100, "typed_cost"])

      described_class.fix!(ingredient: sugar)
      expect(zero.reload.cost_per_unit_cents).to eq(100)
    end

    it "has no fix when nothing has a price, not even the typed cost" do
      sugar.update!(cost_per_unit_cents: 0)
      batch(sugar, qty: 10, cost: 0)

      expect(described_class.new.rows.sole.problems.sole).not_to be_fixable
    end
  end

  it "narrows to one branch and one kind" do
    batch(flour, qty: 10, cost: 0, loc: kitchen)
    batch(flour, qty: 10, cost: 900, loc: branch)

    expect(described_class.new(location_id: branch.id).rows.sole.problems.map(&:kinds)).to eq([%w[far_off]])
    expect(described_class.new(kind: "zero_price").rows.sole.problems.map(&:kinds)).to eq([%w[zero_price]])
    expect(described_class.new(kind: "zero_price").counts).to eq("zero_price" => 1, "far_off" => 1)
  end

  it "shows every problem when the kind asked for has none here" do
    batch(flour, qty: 10, cost: 900, loc: branch)

    check = described_class.new(location_id: branch.id, kind: "zero_price")
    expect(check.kind).to be_nil
    expect(check.rows.sole.problems.map(&:kinds)).to eq([%w[far_off]])
  end

  it "puts the biggest effect on stock value first" do
    batch(flour, qty: 1, cost: 0)
    batch(sugar, qty: 100, cost: 100)
    batch(sugar, qty: 100, cost: 100)
    batch(sugar, qty: 100, cost: 0)

    expect(described_class.new.rows.map(&:ingredient)).to eq([sugar, flour])
  end

  describe ".fix!" do
    it "gives the fixable batches the last invoice price and records the change" do
      zero = batch(flour, qty: 10, cost: 0)
      far = batch(flour, qty: 5, cost: 400)

      fixed = described_class.fix!(ingredient: flour)

      expect(fixed).to contain_exactly(zero, far)
      expect([zero.reload, far.reload].map(&:cost_per_unit_cents)).to eq([100, 100])
      audit = zero.audits.last
      expect(audit.audited_changes["cost_per_unit_cents"].map(&:to_d)).to eq([0, 100])
      expect(described_class.new.rows).to be_empty
    end

    it "only touches the batches asked for" do
      zero = batch(flour, qty: 10, cost: 0)
      far = batch(flour, qty: 5, cost: 400)

      described_class.fix!(ingredient: flour, batch_ids: [far.id.to_s])

      expect(zero.reload.cost_per_unit_cents).to eq(0)
      expect(far.reload.cost_per_unit_cents).to eq(100)
    end
  end
end
