# frozen_string_literal: true

require "rails_helper"

RSpec.describe Inventory::CorrectStockTakeLine do
  let(:company) { create(:company) }
  let(:user) { create(:user, :owner, company: company) }
  let(:category) { create(:ingredient_category, company: company) }
  let(:cafe) { create(:location, :central_kitchen, company: company, name: "Cafe") }
  let(:spread) { create(:ingredient, company: company, ingredient_category: category, unit: "g", quantity_on_hand: 0) }

  before do
    Current.company = company
    allow(Turbo::StreamsChannel).to receive(:broadcast_append_to)
    spread.ingredient_units.create!(unit: "gallons", base_units_per_unit: 10_000, company: company)
    create(:ingredient_location, location: cafe, ingredient: spread, quantity_on_hand: 42_000)
    StockBatch.create!(ingredient: spread, location: cafe, quantity_received: 12_000, quantity_remaining: 12_000,
                       cost_per_unit_cents: 14.6, received_on: 10.days.ago.to_date, batch_reference: "OLD-1")
    StockBatch.create!(ingredient: spread, location: cafe, quantity_received: 30_000, quantity_remaining: 30_000,
                       cost_per_unit_cents: 14.6, received_on: 5.days.ago.to_date, batch_reference: "OLD-2")
  end

  # 2500 typed meaning grams, saved in the 10 kg unit: the take adds 24,958 kg.
  def applied_take(typed: 2500, unit: "gallons")
    take = StockTake.create!(company: company, user: user, location: cafe, status: "completing", started_at: 1.day.ago)
    item = take.stock_take_items.create!(ingredient: spread, expected_quantity: 42_000,
                                         counted_quantity: typed, counted_unit: unit, reason: "unknown")
    item.calculate_variance!
    item.save!
    Inventory::CompleteStockTakeJob.perform_now(take.id, user.id)
    take.reload
  end

  def on_hand = IngredientLocation.find_by!(ingredient: spread, location: cafe).quantity_on_hand.to_d
  def batches = StockBatch.where(ingredient: spread, location: cafe)

  it "rewrites the line, its correction row, batches and balance as if typed right" do
    take = applied_take
    item = take.stock_take_items.first
    old = StockAdjustment.find_by!(source: take)
    expect(on_hand).to eq(25_000_000)

    described_class.new(item: item, counted_quantity: 2500, counted_unit: "g").call

    item.reload
    expect(item.counted_quantity.to_d).to eq(2500)
    expect(item.counted_unit).to eq("g")
    expect(item.variance.to_d).to eq(-39_500)
    expect(item.adjusted).to be(true)
    expect(item.reason).to eq("unknown")

    rows = StockAdjustment.where(source: take).to_a
    expect(rows.size).to eq(1)
    expect(StockAdjustment.exists?(old.id)).to be(false)
    expect(rows.first.quantity_delta.to_d).to eq(-39_500)
    expect(rows.first.balance_after.to_d).to eq(2500)
    expect(rows.first.created_at).to be_within(1.second).of(old.created_at)
    expect(rows.first.unit_cost_cents.to_d).to eq(14.6)

    expect(on_hand).to eq(2500)
    expect(spread.reload.quantity_on_hand.to_d).to eq(2500)
    expect(batches.find_by(batch_reference: "ADJ-#{old.id}")).to be_nil
    expect(batches.sum(:quantity_remaining).to_d).to eq(2500)
    expect(batches.find_by(batch_reference: "OLD-1").quantity_remaining.to_d).to eq(0)
  end

  it "plans without writing" do
    take = applied_take
    plan = described_class.new(item: take.stock_take_items.first, counted_quantity: 2500, counted_unit: "g").plan

    expect(plan[:new_variance]).to eq("-39500.0")
    expect(plan[:on_hand_after]).to eq("2500.0")
    expect(on_hand).to eq(25_000_000)
  end

  it "refuses when the ingredient moved at the location after the take" do
    take = applied_take
    StockAdjustment.create!(ingredient: spread, user: user, location: cafe, quantity_delta: -100,
                            adjustment_type: "consumption")

    expect do
      described_class.new(item: take.stock_take_items.first, counted_quantity: 2500, counted_unit: "g").call
    end.to raise_error(described_class::Error, /movement/)
    expect(StockAdjustment.where(source: take).sum(:quantity_delta).to_d).to eq(24_958_000)
  end

  it "refuses to undo a removal" do
    take = applied_take(typed: 1, unit: "g")

    expect do
      described_class.new(item: take.stock_take_items.first, counted_quantity: 2500, counted_unit: "g").call
    end.to raise_error(described_class::Error, /removal/)
  end
end
