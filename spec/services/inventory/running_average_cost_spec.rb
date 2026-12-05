# frozen_string_literal: true

require "rails_helper"

RSpec.describe Inventory::RunningAverageCost do
  describe ".next_average" do
    def next_average(**args) = described_class.next_average(**args)

    it "weighs what is on hand against what comes in" do
      # 10 kg at 100, then 10 kg at 120 → 110
      expect(next_average(average: 100, on_hand: 10, quantity: 10, unit_cost: 120)).to eq(110)
      # 30 kg at 100, then 10 kg at 200 → 125
      expect(next_average(average: 100, on_hand: 30, quantity: 10, unit_cost: 200)).to eq(125)
    end

    it "lets new stock set the price when nothing is on hand, or less than nothing" do
      expect(next_average(average: 100, on_hand: 0, quantity: 5, unit_cost: 140)).to eq(140)
      expect(next_average(average: 100, on_hand: -3, quantity: 5, unit_cost: 140)).to eq(140)
    end

    it "starts from the first price when there is no average yet" do
      expect(next_average(average: nil, on_hand: 4, quantity: 5, unit_cost: 90)).to eq(90)
    end

    it "does not move when nothing comes in" do
      expect(next_average(average: 100, on_hand: 4, quantity: 0, unit_cost: 90)).to eq(100)
    end

    it "keeps fractions of a cent per unit" do
      expect(next_average(average: 1, on_hand: 2, quantity: 1, unit_cost: 0)).to eq(BigDecimal("0.6666666667"))
    end
  end

  describe ".after_change" do
    def after(**args) = described_class.after_change(**args)

    it "takes a reversed receipt back out" do
      # 10 at 100 + 10 at 120 = 110 on 20; taking the 120s out leaves 100
      expect(after(average: 110, on_hand: 20, quantity: -10, value_cents: -1200)).to eq(100)
    end

    it "spreads a price correction over what is on hand" do
      expect(after(average: 100, on_hand: 10, quantity: 0, value_cents: 200)).to eq(120)
    end

    it "keeps the average when nothing would be left, or the value would go below zero" do
      expect(after(average: 100, on_hand: 5, quantity: -5, value_cents: -600)).to eq(100)
      expect(after(average: 100, on_hand: 0, quantity: 0, value_cents: 500)).to eq(100)
      expect(after(average: 100, on_hand: 10, quantity: -2, value_cents: -5000)).to eq(100)
    end
  end

  describe ".record!" do
    let(:category) { IngredientCategory.create!(name: "Dry", position: 1, company: Current.company) }
    let(:kitchen) { create(:location, :central_kitchen, company: Current.company) }
    let(:rice) do
      Ingredient.create!(name: "Rice", ingredient_category: category, unit: "kg",
        cost_per_unit_cents: 100, quantity_on_hand: 0, company: Current.company)
    end

    it "reads on hand from the batches, before they change" do
      rice.update_columns(average_cost_cents: 100)
      StockBatch.create!(ingredient: rice, location: kitchen, quantity_received: 30, quantity_remaining: 30,
        cost_per_unit_cents: 100, received_on: Date.current)

      described_class.record!(ingredient: rice, quantity: 10, value_cents: 2000)

      expect(rice.reload.average_cost_cents).to eq(125)
      expect(rice.average_cost_at).to be_present
      expect(rice.cost_per_unit_cents).to eq(100) # the typed cost is untouched
    end

    def shelf(qty, cost)
      StockBatch.create!(ingredient: rice, location: kitchen, quantity_received: qty, quantity_remaining: qty,
        cost_per_unit_cents: cost, received_on: Date.current)
    end

    it "keeps the average when stock runs out, and lets the next receipt set the price" do
      rice.update_columns(average_cost_cents: 100)
      batch = shelf(10, 100)
      Inventory::BatchLedger.draw(StockBatch.where(id: batch.id), 10) # all used
      expect(rice.reload.average_cost_cents).to eq(100)

      described_class.record!(ingredient: rice, quantity: 5, value_cents: 700)

      expect(rice.reload.average_cost_cents).to eq(140)
    end

    it "starts a new ingredient from its first receipt" do
      described_class.record!(ingredient: rice, quantity: 4, value_cents: 360)

      expect(rice.reload.average_cost_cents).to eq(90)
    end

    it "starts from the stock already on the shelf when there is no average yet" do
      shelf(10, 80) # counted in, never received on an invoice

      described_class.record!(ingredient: rice, quantity: 10, value_cents: 1200)

      expect(rice.reload.average_cost_cents).to eq(100) # (10 × 80 + 10 × 120) / 20
    end

    it "counts free units at zero alongside stock" do
      rice.update_columns(average_cost_cents: 110)
      shelf(10, 110)

      described_class.record!(ingredient: rice, quantity: 1, value_cents: 0) # 1 free

      expect(rice.reload.average_cost_cents).to eq(100) # 1,100 for 11
    end

    it "keeps the average when only free units arrive and nothing is on hand" do
      rice.update_columns(average_cost_cents: 110)

      described_class.record!(ingredient: rice, quantity: 1, value_cents: 0)

      expect(rice.reload.average_cost_cents).to eq(110)
    end
  end

  describe ".seed" do
    let(:company) { Current.company }
    let(:category) { IngredientCategory.create!(name: "Prep", position: 1, company: company) }
    let(:kitchen) { create(:location, :central_kitchen, company: company) }
    let(:branch) { create(:location, company: company) }

    def ingredient(name, cost: 100)
      Ingredient.create!(name: name, ingredient_category: category, unit: "kg",
        cost_per_unit_cents: cost, quantity_on_hand: 0, company: company)
    end

    def batch(ing, qty:, cost:, loc: kitchen, remaining: qty)
      StockBatch.create!(ingredient: ing, location: loc, quantity_received: qty,
        quantity_remaining: remaining, cost_per_unit_cents: cost, received_on: Date.current)
    end

    let(:flour) { ingredient("Flour") }

    it "starts from the stock on hand in every branch, without touching the typed cost" do
      batch(flour, qty: 10, cost: 100, loc: kitchen)
      batch(flour, qty: 30, cost: 200, loc: branch)
      batch(flour, qty: 50, cost: 999, remaining: 0) # used up

      seed = described_class.seed.sole

      expect([seed.source, seed.average_cents, seed.on_hand]).to eq(["stock", 175, 40])
      flour.reload
      expect(flour.average_cost_cents).to eq(175)
      expect(flour.average_cost_at).to be_present
      expect(flour.cost_per_unit_cents).to eq(100)
      expect(flour.audits.where("audited_changes ? 'average_cost_cents'")).to be_empty
    end

    it "uses the last invoice price when nothing is in stock" do
      invoice = instance_double(VendorInvoice)
      allow(Inventory::IngredientLastInvoiceCost).to receive(:batch_call)
        .and_return(flour => Inventory::IngredientLastInvoiceCost::Result.new(unit_cost_cents: 130, invoice: invoice, invoice_count: 1))

      seed = described_class.seed(ingredients: [flour]).sole

      expect([seed.source, seed.average_cents]).to eq(["last_invoice", 130])
    end

    it "keeps the average it had when there is no stock and no invoice" do
      flour.update_columns(average_cost_cents: 150)

      seed = described_class.seed(ingredients: [flour]).sole

      expect([seed.source, seed.average_cents, seed.changed?]).to eq(["kept", 150, false])
    end

    it "writes nothing in a dry run" do
      batch(flour, qty: 10, cost: 100)

      expect(described_class.seed(dry_run: true).sole.average_cents).to eq(100)
      expect(flour.reload.average_cost_cents).to be_nil
    end
  end
end
