# frozen_string_literal: true

require "rails_helper"

# Batches at a location must always hold max(0, balance). Before the ledger,
# a removal larger than the batches dropped the shortfall while the next
# addition kept its full quantity, so every negative balance came back as
# phantom batch stock.
RSpec.describe Inventory::BatchLedger do
  include ActiveJob::TestHelper

  let(:user) { create(:user, :owner) }
  let(:location) { create(:location) }
  let(:category) { create(:ingredient_category) }
  let(:ingredient) { create(:ingredient, ingredient_category: category, quantity_on_hand: 0, cost_per_unit_cents: 100) }

  def move!(qty, type: qty.positive? ? "manual_add" : "manual_remove")
    StockAdjustment.create!(
      ingredient: ingredient, user: user, location: location,
      quantity_delta: qty, adjustment_type: type, maintain_batches: true
    )
  end

  def balance = Inventory::BatchLedger.balance_at(ingredient, location)
  def batch_total = ingredient.stock_batches.where(location: location).sum(:quantity_remaining).to_d

  it "lets an addition pay back a negative balance before it keeps anything" do
    move!(100)
    move!(-150)
    expect(balance).to eq(-50)
    expect(batch_total).to eq(0)

    move!(200)
    batch = ingredient.stock_batches.order(:created_at).last
    expect(balance).to eq(150)
    expect(batch.quantity_received).to eq(200)
    expect(batch.quantity_remaining).to eq(150)
    expect(batch.deficit_covered).to eq(50)
    expect(batch_total).to eq(150)
  end

  it "keeps nothing in the batch when the addition does not clear the deficit" do
    move!(-80)
    move!(30)

    expect(balance).to eq(-50)
    expect(batch_total).to eq(0)
    expect(ingredient.stock_batches.last.deficit_covered).to eq(30)
  end

  it "holds batches at max(0, balance) through a run of mixed movements" do
    [40, -60, 25, -10, 100, -30, -90, 15].each do |qty|
      move!(qty)
      expect(batch_total).to eq([balance, 0].max)
    end
  end

  it "sizes a stock-take overage by what is left after the deficit" do
    move!(-500)
    StockAdjustment.create!(
      ingredient: ingredient, user: user, location: location, quantity_delta: 520,
      adjustment_type: "cycle_count_correction", maintain_batches: true, batch_cost_per_unit_cents: 100
    )

    expect(balance).to eq(20)
    expect(batch_total).to eq(20)
  end

  it "lets later stock reach dated batches instead of a phantom one" do
    move!(-300)
    move!(300) # covers the deficit: nothing left in this batch
    dated = described_class.add(
      ingredient: ingredient, location: location, quantity: 50,
      cost_per_unit_cents: 100, received_on: Date.current, expires_on: Date.current + 3
    )
    StockAdjustment.create!(ingredient: ingredient, user: user, location: location, stock_batch: dated,
                            quantity_delta: 50, adjustment_type: "vendor_invoice")
    move!(-50)

    expect(dated.reload.quantity_remaining).to eq(0)
    expect(StockBatch.expiring_soon.where(ingredient: ingredient)).to be_empty
  end

  describe "manufacturing" do
    let(:input) { create(:ingredient, ingredient_category: category, quantity_on_hand: 0, cost_per_unit_cents: 100) }
    let(:output) { create(:ingredient, ingredient_category: category, quantity_on_hand: 0, cost_per_unit_cents: 0) }
    let(:kitchen) { create(:location, :central_kitchen) }
    let(:template) do
      template = ManufacturingTemplate.create!(name: "Sauce", output_ingredient: output, yield_quantity: 10, active: false)
      ManufacturingTemplateLine.create!(manufacturing_template: template, ingredient: input, quantity_used: 10)
      template.update!(active: true)
      template
    end

    before do
      StockAdjustment.create!(ingredient: input, user: user, location: kitchen, quantity_delta: 100,
                              adjustment_type: "manual_add", maintain_batches: true)
      # Sold ahead of the day's manufacturing.
      StockAdjustment.create!(ingredient: output, user: user, location: kitchen, quantity_delta: -4,
                              adjustment_type: "consumption", maintain_batches: true)
    end

    def run!
      Inventory::RunManufacturingService.new(
        template: template, user: user, location: kitchen, runs_count: 1, shelf_life_days: 3
      ).call
    end

    it "fills the output batch only past the deficit and can still be undone" do
      run = run!
      batch = run.output_batch

      expect(kitchen.ingredient_stock(output).quantity_on_hand).to eq(6)
      expect(batch.quantity_received).to eq(10)
      expect(batch.quantity_remaining).to eq(6)
      expect(batch.deficit_covered).to eq(4)
      expect(run.reversible?).to be(true)

      Inventory::ReverseManufacturingRunService.new(run: run, user: user).call

      expect(kitchen.ingredient_stock(output).reload.quantity_on_hand).to eq(-4)
      expect(output.stock_batches.where(location: kitchen).sum(:quantity_remaining)).to eq(0)
      expect(kitchen.ingredient_stock(input).reload.quantity_on_hand).to eq(100)
    end

    it "is no longer reversible once any of the output has been used" do
      run = run!
      StockAdjustment.create!(ingredient: output, user: user, location: kitchen, quantity_delta: -1,
                              adjustment_type: "consumption", maintain_batches: true)

      expect(run.reload.reversible?).to be(false)
    end
  end
end

RSpec.describe StockBatch do
  let(:ingredient) { create(:ingredient) }

  def batch!(expires_on, remaining: 5)
    described_class.create!(ingredient: ingredient, quantity_received: 5, quantity_remaining: remaining,
                            cost_per_unit_cents: 1, received_on: Date.current - 10, expires_on: expires_on)
  end

  it "splits expired batches from ones expiring within the window" do
    old = batch!(Date.current - 1)
    today = batch!(Date.current)
    soon = batch!(Date.current + StockBatch::EXPIRING_SOON_DAYS)
    later = batch!(Date.current + StockBatch::EXPIRING_SOON_DAYS + 1)
    used_up = batch!(Date.current - 3, remaining: 0)

    expect(described_class.expired).to contain_exactly(old)
    expect(described_class.expiring_soon).to contain_exactly(today, soon)
    expect(described_class.expiring_soon).not_to include(later, used_up)
  end
end
