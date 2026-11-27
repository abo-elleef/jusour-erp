# frozen_string_literal: true

require "rails_helper"

# Movements booked before stock_adjustments.source existed get their document
# back from the reason text the booking service wrote.
RSpec.describe Inventory::BackfillAdjustmentSources do
  let(:branch) { create(:location) }
  let(:user) { create(:user, company: Current.company) }
  let(:bread) { create(:ingredient, quantity_on_hand: 0) }

  def movement(type, notes, at: Time.current, location: branch)
    StockAdjustment.create!(ingredient: bread, user: user, location: location, quantity_delta: -1,
      adjustment_type: type, reason_notes: notes, created_at: at)
  end

  it "picks the branch's order of that number up to the movement's day, not another day's" do
    older = create(:order, user: user, location: branch, order_number: "7", business_date: Date.new(2026, 11, 20))
    create(:order, user: user, location: branch, order_number: "7", business_date: Date.new(2026, 11, 26))
    create(:order, user: user, location: create(:location), order_number: "7", business_date: Date.new(2026, 11, 22))
    row = movement("consumption", "Auto-deducted from Order 7", at: Time.zone.parse("2026-11-22 12:00"))

    described_class.call(apply: true)

    expect(row.reload.source).to eq(older)
  end

  it "links the stock take and the cleared location, and leaves typed notes alone" do
    take = StockTake.create!(location: branch, company: Current.company, user: user, status: "completed")
    counted = movement("cycle_count_correction", "Stock take ##{take.id}")
    cleared = movement("clear_all_stock", "تصفير كل المخزون في الفرع")
    typed = movement("cycle_count_correction", "تصحيح الجرد يوم ٢٢ / ٩")

    result = described_class.call(apply: true)

    expect(counted.reload.source).to eq(take)
    expect(cleared.reload.source).to eq(branch)
    expect(typed.reload.source).to be_nil
    expect(result.unmatched["cycle_count_correction"]).to eq(1)
  end

  it "saves nothing on a dry run" do
    take = StockTake.create!(location: branch, company: Current.company, user: user, status: "completed")
    row = movement("cycle_count_correction", "Stock take ##{take.id}")

    result = described_class.call

    expect(result.linked["cycle_count_correction"]).to eq(1)
    expect(row.reload.source).to be_nil
  end
end
