# frozen_string_literal: true

require "rails_helper"

RSpec.describe Customers::FollowUpSpread do
  include ActiveSupport::Testing::TimeHelpers

  let(:company) { create(:company, feature_overrides: { "ar_credit_sales" => true }) }
  let(:senior) { create(:user, company: company) }
  let(:junior) { create(:user, company: company) }
  let(:location) { create(:location, company: company) }

  # Saturday 2027-01-02, so the window starts Sunday 2027-01-03.
  around { |example| travel_to(Date.new(2027, 1, 2)) { example.run } }

  before { Current.company = company }

  def customer(rep, sales: [], **attrs)
    @phone = (@phone || 1_000_000) + 1
    create(:customer, company: company, assigned_user: rep, email: nil, phone: "0101#{@phone}", **attrs).tap do |c|
      sales.each do |date|
        CustomerInvoice.create!(company: company, customer: c, user: senior, location: location, invoice_date: date)
          .tap { |i| i.update_columns(status: "historical") }
      end
    end
  end

  it "spreads each rep's customers over the window's working days, Fridays off" do
    customers = Array.new(10) { customer(senior, sales: [Date.current - 30]) }
    plan = described_class.new(company, window_days: 7)

    expect(plan.days).to eq([3, 4, 5, 6, 7, 9].map { |d| Date.new(2027, 1, d) })
    dates = customers.map { |c| plan.assignments[c.id] }
    expect(dates.tally.values.max - dates.tally.values.min).to be <= 1
    expect(dates.none?(&:friday?)).to be(true)
  end

  it "keeps customers with their own rep, so a bigger list means more a day" do
    big = Array.new(12) { customer(senior, sales: [Date.current - 40]) }
    small = Array.new(6) { customer(junior, sales: [Date.current - 40]) }
    plan = described_class.new(company, window_days: 7)

    expect(plan.summary[senior.id]).to include("customers" => 12, "per_day_max" => 2)
    expect(plan.summary[junior.id]).to include("customers" => 6, "per_day_max" => 1)
    expect((big + small).map { |c| plan.assignments[c.id] }.compact.size).to eq(18)
  end

  it "puts the most promising customers first and never-bought last" do
    never = customer(senior)
    lapsed = customer(senior, sales: [Date.current - 400])
    one_time = customer(senior, sales: [Date.current - 35])
    repeat = customer(senior, sales: [Date.current - 60, Date.current - 40])
    plan = described_class.new(company, window_days: 7)

    order = [repeat, one_time, lapsed, never].map { |c| plan.assignments[c.id] }
    expect(order).to eq(order.sort)
    expect(plan.assignments[repeat.id]).to eq(Date.new(2027, 1, 3))
  end

  it "skips stale, unassigned, already-dated and inactive-rep customers" do
    stale = customer(senior, sales: [Date.current - 800])
    unassigned = customer(nil, sales: [Date.current - 10])
    dated = customer(senior, sales: [Date.current - 10], next_follow_up_at: Date.new(2027, 2, 1))
    gone = create(:user, company: company, active: false)
    retired = customer(gone, sales: [Date.current - 10])
    plan = described_class.new(company, window_days: 7)

    expect(plan.assignments.keys).not_to include(stale.id, unassigned.id, dated.id, retired.id)
    expect(plan.skipped).to include(stale: 1, unassigned: 1, already_dated: 1, inactive_rep: 1)
  end

  it "skips customers with no phone, but keeps one with only a secondary phone" do
    no_phone = customer(senior, sales: [Date.current - 10], phone: nil, email: "x@example.com")
    second_only = customer(senior, sales: [Date.current - 10], phone: nil, phone_secondary: "01099999999", email: "y@example.com")
    plan = described_class.new(company, window_days: 7)

    expect(plan.assignments).not_to have_key(no_phone.id)
    expect(plan.assignments).to have_key(second_only.id)
    expect(plan.skipped).to include(no_phone: 1)
  end

  it "writes the dates on apply! and leaves existing ones" do
    fresh = customer(senior, sales: [Date.current - 40])
    dated = customer(senior, sales: [Date.current - 40], next_follow_up_at: Date.new(2027, 2, 1))

    expect(described_class.new(company, window_days: 7).apply!).to eq(1)
    expect(fresh.reload.next_follow_up_at).to eq(Date.new(2027, 1, 3))
    expect(dated.reload.next_follow_up_at).to eq(Date.new(2027, 2, 1))
  end

  it "never dates a follow-up sooner than the cadence after the last sale" do
    recent = customer(senior, sales: [Date.current - 10]) # 2026-12-23 + 30 = 2027-01-22 (Fri) -> Sat 23rd
    older = customer(senior, sales: [Date.current - 40])
    plan = described_class.new(company, window_days: 7)

    expect(plan.assignments[recent.id]).to eq(Date.new(2027, 1, 23))
    expect(plan.days).to include(plan.assignments[older.id])
  end

  it "moves already-dated follow-ups that are too soon after the last sale" do
    too_soon = customer(senior, sales: [Date.current - 5], next_follow_up_at: Date.new(2027, 1, 4))
    fine = customer(senior, sales: [Date.current - 40], next_follow_up_at: Date.new(2027, 1, 4))
    later = customer(senior, sales: [Date.current - 5], next_follow_up_at: Date.new(2027, 3, 1))
    plan = described_class.new(company)

    expect(plan.too_soon_after_sale).to eq(too_soon.id => [Date.new(2027, 1, 4), Date.new(2027, 1, 27)])
    expect(plan.push_too_soon_after_sale!).to eq(1)
    expect(too_soon.reload.next_follow_up_at).to eq(Date.new(2027, 1, 27))
    expect(fine.reload.next_follow_up_at).to eq(Date.new(2027, 1, 4))
    expect(later.reload.next_follow_up_at).to eq(Date.new(2027, 3, 1))
  end
end
