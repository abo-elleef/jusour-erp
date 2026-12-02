# frozen_string_literal: true

require "rails_helper"

RSpec.describe Inventory::ResyncLocationBatches do
  let(:location) { create(:location) }
  let(:ingredient) { create(:ingredient, quantity_on_hand: 0, cost_per_unit_cents: 100) }

  def balance!(qty)
    IngredientLocation.create!(ingredient: ingredient, location: location, quantity_on_hand: qty, reorder_threshold: 0)
  end

  def batch!(remaining, received_on:, expires_on: nil, location: self.location, cost: 100)
    StockBatch.create!(ingredient: ingredient, location: location, quantity_received: [remaining, 1].max,
                       quantity_remaining: remaining, cost_per_unit_cents: cost,
                       received_on: received_on, expires_on: expires_on)
  end

  def batch_total = ingredient.stock_batches.where(location: location).sum(:quantity_remaining).to_d

  it "trims the excess oldest-first, so the stale and expired batches go first" do
    balance!(1_000)
    phantom = batch!(500, received_on: Date.current - 100)
    expired = batch!(3_000, received_on: Date.current - 90, expires_on: Date.current - 5)
    recent = batch!(1_000, received_on: Date.current - 10, expires_on: Date.current + 20)

    result = described_class.new(ingredient: ingredient, location: location).call

    expect(phantom.reload.quantity_remaining).to eq(0)
    expect(expired.reload.quantity_remaining).to eq(0)
    expect(recent.reload.quantity_remaining).to eq(1_000)
    expect(batch_total).to eq(1_000)
    expect(result.trimmed).to eq(3_500)
  end

  it "zeros negative batches and empties all batches when the balance is negative" do
    balance!(-40)
    negative = batch!(-25, received_on: Date.current - 30)
    leftover = batch!(60, received_on: Date.current - 20)

    described_class.new(ingredient: ingredient, location: location).call

    expect(negative.reload.quantity_remaining).to eq(0)
    expect(leftover.reload.quantity_remaining).to eq(0)
    expect(IngredientLocation.find_by(ingredient: ingredient, location: location).quantity_on_hand).to eq(-40)
  end

  it "adds one batch at the location's cost when the balance is above the batches" do
    balance!(80)
    batch!(30, received_on: Date.current - 5, cost: 200)

    result = described_class.new(ingredient: ingredient, location: location).call

    added = ingredient.stock_batches.find_by(batch_reference: "RESYNC-#{Date.current.strftime('%Y%m%d')}")
    expect(result.added).to eq(50)
    expect(added.quantity_remaining).to eq(50)
    expect(added.cost_per_unit_cents).to eq(200)
    expect(batch_total).to eq(80)
  end

  it "empties batches that belong to no location" do
    loose = batch!(20, received_on: Date.current - 200, location: nil)

    described_class.new(ingredient: ingredient, location: nil).call

    expect(loose.reload.quantity_remaining).to eq(0)
  end

  it "plans without writing and leaves balances and movements alone" do
    balance!(10)
    stale = batch!(90, received_on: Date.current - 50)

    result = nil
    expect {
      result = described_class.new(ingredient: ingredient, location: location).plan
    }.not_to change(StockAdjustment, :count)

    expect(result.changes.map(&:to)).to eq([10])
    expect(stale.reload.quantity_remaining).to eq(90)
    expect(IngredientLocation.find_by(ingredient: ingredient, location: location).quantity_on_hand).to eq(10)
  end

  it "reports nothing to do when batches already match" do
    balance!(15)
    batch!(15, received_on: Date.current)

    expect(described_class.new(ingredient: ingredient, location: location).plan).not_to be_changed
  end
end
