# frozen_string_literal: true

require "rails_helper"

RSpec.describe Accounting::StaffStatementService do
  let(:company) { create(:company) }
  let(:owner)   { create(:user, :owner, company: company) }
  let(:staff)   { create(:user, company: company, role: "cashier", monthly_salary_cents: 300_000) }
  let(:safe) do
    Treasury.create!(company: company, name: "Safe", treasury_type: "safe",
                     opening_balance_cents: 1_000_000, balance_cents: 1_000_000)
  end

  before do
    Current.company = company
    pay(Voucher::PAYMENT, 100_000, Date.new(2026, 6, 10))
    pay(Voucher::PAYMENT, 50_000, Date.new(2026, 7, 5))
    pay(Voucher::RECEIPT, 20_000, Date.new(2026, 8, 1))
  end

  def pay(direction, cents, date)
    Accounting::RecordVoucherService.new(direction: direction, treasury: safe, user: owner, amount_cents: cents,
                                         voucher_date: date, party_type: "User", party_id: staff.id).call
  end

  it "lists oldest first, as a statement reads, with the running balance over the whole account" do
    lines = described_class.new(staff).lines.to_a
    expect(lines.map(&:running_balance_cents)).to eq([-100_000, -150_000, -130_000])
  end

  it "keeps each row's running balance when a date range hides earlier rows" do
    statement = described_class.new(staff, from: Date.new(2026, 7, 1), to: Date.new(2026, 7, 31))

    expect(statement.lines.map(&:running_balance_cents)).to eq([-150_000])
    expect(statement.opening_balance_cents).to eq(-100_000)
    expect(statement.closing_balance_cents).to eq(-150_000)
    expect(statement.range_debit_cents).to eq(50_000)
    expect(statement.range_credit_cents).to eq(0)
  end

  describe "#pending_payroll_months" do
    include ActiveSupport::Testing::TimeHelpers

    def finalize!(month)
      Accounting::FinalizePayrollService.new(staff, month, finalized_by: owner).call
    end

    it "lists the months after the last recorded one, newest first, as live figures" do
      travel_to(Time.zone.local(2026, 8, 20, 10)) do
        staff.update!(employment_start_on: Date.new(2026, 6, 1))
        finalize!(Date.new(2026, 6, 1))
        PayrollAdjustment.create!(user: staff, recorded_by: owner, kind: "bonus", unit_type: "fixed",
                                  amount_cents: 7_000, payroll_month: Date.new(2026, 8, 1), happened_at: Date.new(2026, 8, 3))

        pending = described_class.new(staff, from: Date.new(2026, 1, 1), to: Date.current).pending_payroll_months

        expect(pending.map(&:payroll_month)).to eq([Date.new(2026, 8, 1), Date.new(2026, 7, 1)])
        expect(pending.first.bonuses_cents).to eq(7_000)
        expect(pending.none?(&:finalized)).to be(true)
      end
    end

    it "keeps a month that was skipped when a later one is recorded first" do
      travel_to(Time.zone.local(2026, 9, 20, 10)) do
        staff.update!(employment_start_on: Date.new(2026, 6, 1))
        finalize!(Date.new(2026, 6, 1))
        finalize!(Date.new(2026, 9, 1))

        pending = described_class.new(staff, from: Date.new(2026, 1, 1), to: Date.current).pending_payroll_months

        expect(pending.map(&:payroll_month)).to eq([Date.new(2026, 8, 1), Date.new(2026, 7, 1)])
      end
    end

    it "is empty once every month in the range is recorded" do
      travel_to(Time.zone.local(2026, 7, 31, 10)) do
        staff.update!(employment_start_on: Date.new(2026, 7, 1))
        finalize!(Date.new(2026, 7, 1))

        expect(described_class.new(staff, from: Date.new(2026, 7, 1), to: Date.current).pending_payroll_months).to be_empty
      end
    end
  end
end
