# frozen_string_literal: true

require "rails_helper"

RSpec.describe Accounting::RecalculatePayrollAdjustments do
  let(:company) { Current.company }
  let(:owner)   { create(:user, :owner, company: company) }
  # 300_000 / 30 = 10_000 a day; 300_000 / 300 h = 1_000 an hour.
  let(:staff)   { create(:user, company: company, monthly_salary_cents: 300_000) }
  let(:month)   { Date.current.beginning_of_month }

  def adjust(kind, unit_type, payroll_month: month, **attrs)
    PayrollAdjustment.create!(user: staff, recorded_by: owner, kind: kind, unit_type: unit_type,
                              payroll_month: payroll_month, happened_at: payroll_month, **attrs)
  end

  def finalize!(payroll_month)
    treasury = Treasury.create!(name: "Payroll Safe #{payroll_month}", treasury_type: "safe",
                                opening_balance_cents: 1_000_000, balance_cents: 1_000_000)
    PayrollSnapshot.create!(
      user: staff, payroll_month: payroll_month, finalized_by: owner, treasury: treasury,
      base_salary_cents: 300_000, daily_rate_cents: 10_000, penalties_cents: 0, bonuses_cents: 0,
      advances_cents: 0, net_pay_cents: 300_000, remaining_pay_cents: 300_000,
      finalized_at: Time.current, paid_on: payroll_month.end_of_month
    )
  end

  it "recalculates an open month's day-based and overtime amounts when the salary changes" do
    penalty  = adjust("penalty", "full_day")
    half     = adjust("bonus", "half_day")
    overtime = adjust("bonus", "overtime", overtime_hours: 2)
    fixed    = adjust("bonus", "fixed", amount_cents: 7_000)
    expect([penalty, half, overtime].map(&:amount_cents)).to eq([10_000, 5_000, 3_000])

    staff.update!(monthly_salary_cents: 600_000)

    expect(penalty.reload.amount_cents).to eq(20_000)
    expect(half.reload.amount_cents).to eq(10_000)
    expect(overtime.reload.amount_cents).to eq(6_000)
    expect(fixed.reload.amount_cents).to eq(7_000)
  end

  it "leaves a finalized month as it was paid" do
    last_month = month.prev_month
    old = adjust("penalty", "full_day", payroll_month: last_month)
    finalize!(last_month)

    staff.update!(monthly_salary_cents: 600_000)

    expect(old.reload.amount_cents).to eq(10_000)
  end

  it "makes the month's pay follow the new salary" do
    adjust("penalty", "full_day")
    staff.update!(monthly_salary_cents: 600_000)

    row = Accounting::MonthlyPayrollService.new(staff.reload, month).call
    expect(row.base_salary_cents).to eq(600_000)
    expect(row.penalties_cents).to eq(20_000)
  end

  it "reports without writing when apply is false" do
    penalty = adjust("penalty", "full_day")
    staff.update_column(:monthly_salary_cents, 600_000) # skips the callback, like old data
    staff.update_column(:hourly_rate_cents, 2_000)

    changes = described_class.call(users: [staff.reload], apply: false)

    expect(changes.size).to eq(1)
    expect(changes.first.old_cents).to eq(10_000)
    expect(changes.first.new_cents).to eq(20_000)
    expect(changes.first.pay_delta_cents).to eq(-10_000)
    expect(penalty.reload.amount_cents).to eq(10_000)

    described_class.call(users: [staff])
    expect(penalty.reload.amount_cents).to eq(20_000)
  end

  it "does nothing when an unrelated user field changes" do
    penalty = adjust("penalty", "full_day")
    expect(described_class).not_to receive(:call)

    staff.update!(name: "Renamed")
    expect(penalty.reload.amount_cents).to eq(10_000)
  end
end
