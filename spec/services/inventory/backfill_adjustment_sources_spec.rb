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

  def order_on(day, number, location: branch, at: nil)
    at ||= day.in_time_zone.change(hour: 14)
    create(:order, user: user, location: location, order_number: number, business_date: day, created_at: at)
  end

  it "picks the branch's order of that number up to the movement's day, not another day's" do
    older = order_on(Date.new(2026, 11, 20), "7")
    order_on(Date.new(2026, 11, 26), "7")
    order_on(Date.new(2026, 11, 22), "7", location: create(:location))
    row = movement("consumption", "Auto-deducted from Order 7", at: Time.zone.parse("2026-11-22 12:00"))

    described_class.call(apply: true)

    expect(row.reload.source).to eq(older)
  end

  it "never picks the next business day's order, which did not exist yet" do
    late_close = order_on(Date.new(2026, 11, 21), "12")
    order_on(Date.new(2026, 11, 22), "12") # created 22 Nov 14:00, after the 03:00 draw-down
    row = movement("consumption", "Auto-deducted from Order 12", at: Time.zone.parse("2026-11-22 03:00"))

    described_class.call(apply: true)

    expect(row.reload.source).to eq(late_close)
  end

  it "re-links draw-downs an earlier run tied to a later order, and clears a link nothing replaces" do
    right = order_on(Date.new(2026, 11, 21), "12")
    wrong = order_on(Date.new(2026, 11, 22), "12")
    wrong_link = movement("consumption", "Auto-deducted from Order 12", at: Time.zone.parse("2026-11-22 03:00"))
    wrong_link.update_columns(source_type: "Order", source_id: wrong.id)
    orphan = movement("consumption", "Auto-deducted from Order 99", at: Time.zone.parse("2026-11-22 03:00"))
    orphan.update_columns(source_type: "Order", source_id: wrong.id)
    fine = movement("consumption", "Auto-deducted from Order 12", at: Time.zone.parse("2026-11-22 16:00"))
    fine.update_columns(source_type: "Order", source_id: wrong.id)

    dry = described_class.call(relink_orders: true)
    expect(dry.linked).to eq("consumption" => 1)
    expect(dry.unmatched).to eq("consumption" => 1)
    expect(wrong_link.reload.source).to eq(wrong)

    described_class.call(apply: true, relink_orders: true)

    expect(wrong_link.reload.source).to eq(right)
    expect(orphan.reload.source).to be_nil
    expect(fine.reload.source).to eq(wrong)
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
