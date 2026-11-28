# frozen_string_literal: true

require "rails_helper"

RSpec.describe Inventory::StockReconciliationService do
  let(:company) { create(:company) }
  let(:user) { create(:user, :owner, company: company, wages_account_code: 2501) }
  let(:bread) { create(:ingredient, company: company, name: "Tortilla", cost_per_unit_cents: 1000) }
  let(:kitchen) { create(:location, :central_kitchen, company: company) }
  let(:branch_a) { create(:location, :branch, company: company) }
  let(:branch_b) { create(:location, :branch, company: company) }
  let(:start_date) { Date.new(2026, 11, 13) }
  let(:end_date) { Date.new(2026, 11, 19) }

  before { Current.company = company }

  def move!(location, type, delta, on: nil, at: nil, transfer: nil, source: nil)
    at ||= on.to_time.change(hour: 12)
    StockAdjustment.create!(ingredient: bread, user: user, location: location, quantity_delta: delta,
                            adjustment_type: type, stock_transfer: transfer, source: source, reason_notes: "test",
                            created_at: at, updated_at: at)
  end

  def transfer(from, to) = create(:stock_transfer, company: company, from_location: from, to_location: to)

  def call(location:, theoretical:)
    described_class.new(bread, start_date, end_date, theoretical_quantity: theoretical, location: location).call
  end

  it "works out expected on hand for one branch and flags a missing recipe as a difference" do
    move!(branch_a, "vendor_invoice", 120, on: Date.new(2026, 11, 10))  # before: opening
    move!(branch_a, "vendor_invoice", 290, on: Date.new(2026, 11, 14))
    move!(branch_a, "transfer_in", 360, on: Date.new(2026, 11, 15), transfer: transfer(kitchen, branch_a))
    move!(branch_a, "waste_spoilage", -10, on: Date.new(2026, 11, 16))
    move!(branch_a, "vendor_invoice", 999, on: Date.new(2026, 11, 20)) # after: ignored

    r = call(location: branch_a, theoretical: 188)

    expect(r.opening).to eq(120)
    expect(r.received).to eq(650)
    expect(r.received_by_group).to include(purchases: 290, transfers_in: 360)
    expect(r.other_out).to eq(10)
    expect(r.other_out_by_group[:waste]).to eq(10)
    expect(r.expected).to eq(120 + 650 - 188 - 10)
    expect(r.book).to eq(120 + 650 - 10)
    expect(r.difference).to eq(188)
  end

  it "matches when sales deductions follow the recipes, and keeps counts out of received and used" do
    move!(branch_a, "vendor_invoice", 100, on: Date.new(2026, 11, 13))
    move!(branch_a, "consumption", -40, on: Date.new(2026, 11, 14))
    move!(branch_a, "cycle_count_correction", -5, on: Date.new(2026, 11, 19))

    r = call(location: branch_a, theoretical: 40)

    expect(r.received).to eq(100)
    expect(r.other_out).to eq(0)
    expect(r.counts).to eq(-5)
    expect(r.expected).to eq(60)
    expect(r.book).to eq(55)
    expect(r.difference).to eq(-5) # the count found 5 fewer: real loss
  end

  it "for all branches, counts stock from the kitchen as received but leaves branch-to-branch transfers out" do
    from_kitchen = transfer(kitchen, branch_a)
    move!(kitchen, "transfer_out", -50, on: Date.new(2026, 11, 14), transfer: from_kitchen)
    move!(branch_a, "transfer_in", 50, on: Date.new(2026, 11, 14), transfer: from_kitchen)
    between = transfer(branch_a, branch_b)
    move!(branch_a, "transfer_out", -20, on: Date.new(2026, 11, 15), transfer: between)
    move!(branch_b, "transfer_in", 20, on: Date.new(2026, 11, 15), transfer: between)
    move!(kitchen, "vendor_invoice", 500, on: Date.new(2026, 11, 13))

    all = call(location: nil, theoretical: 0)
    expect(all.received).to eq(50)
    expect(all.other_out).to eq(0)
    expect(all.book).to eq(50)

    one = call(location: branch_a, theoretical: 0)
    expect(one.received).to eq(50)
    expect(one.other_out).to eq(20)
    expect(one.book).to eq(30)
  end

  it "puts a sale's draw-down on its order's business day, even when completed after midnight" do
    move!(branch_a, "vendor_invoice", 100, on: Date.new(2026, 11, 10))
    placed = Time.zone.local(2026, 11, 19, 23, 0)
    late = create(:order, user: user, company: company, status: "completed", location: branch_a,
                          placed_at: placed, created_at: placed)
    late.update_columns(business_date: Date.new(2026, 11, 19))
    # Completed at the shift close, 03:00 on the next calendar day.
    move!(branch_a, "consumption", -4, at: Time.zone.local(2026, 11, 20, 3, 0), source: late)

    r = call(location: branch_a, theoretical: 4)
    expect(r.book).to eq(96)
    expect(r.difference).to eq(0)

    usage = Inventory::IngredientUsageService.new(bread, start_date, end_date, location_id: branch_a.id).call
    expect(usage[:actual_quantity]).to eq(4)

    next_day = described_class.new(bread, Date.new(2026, 11, 20), Date.new(2026, 11, 20),
                                   theoretical_quantity: 0, location: branch_a).call
    expect(next_day.opening).to eq(96)
    expect(next_day.difference).to eq(0)
  end
end
