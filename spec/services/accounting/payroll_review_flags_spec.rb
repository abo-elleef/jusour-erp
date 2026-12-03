# frozen_string_literal: true

require "rails_helper"

RSpec.describe Accounting::PayrollReviewFlags do
  let(:company) { create(:company) }
  let(:owner) { create(:user, :owner, company: company) }
  let(:staff) do
    create(:user, company: company, role: "cashier", monthly_salary_cents: 300_000,
                  employment_start_on: Date.new(2026, 1, 1))
  end
  let(:june) { Date.new(2026, 6, 1) }
  let(:july) { Date.new(2026, 7, 1) }
  let(:treasury) do
    Treasury.create!(company: company, name: "Safe", treasury_type: "safe",
                     opening_balance_cents: 5_000_000, balance_cents: 5_000_000)
  end

  before { Current.company = company }

  def present_status = company.attendance_statuses.find_by!(code: "present")

  def mark_present(user, month, days)
    days.times do |i|
      StaffAttendance.create!(company: company, user: user, recorded_by: owner,
                              attendance_status: present_status, date: month + i.days)
    end
  end

  def flags_for(user, month)
    row = Accounting::MonthlyPayrollService.new(user, month).call
    described_class.for_rows([row], month).fetch(user.id, [])
  end

  def keys_for(user, month) = flags_for(user, month).map(&:key)

  def advance(user, cents, date)
    Accounting::RecordVoucherService.new(direction: Voucher::PAYMENT, treasury: treasury, user: owner,
                                         amount_cents: cents, voucher_date: date,
                                         party_type: "User", party_id: user.id).call
  end

  describe "no attendance" do
    it "flags an attendance-paid employee with no day marked" do
      expect(keys_for(staff, june)).to include(:no_attendance)
      expect(flags_for(staff, june).first).to be_red
    end

    it "does not flag once attendance is marked" do
      mark_present(staff, june, 30)
      expect(keys_for(staff, june)).not_to include(:no_attendance)
    end

    # Fixed monthly salary (the employee's "paid by attendance" is off):
    # attendance doesn't change pay, so a month without it is normal.
    it "does not flag a fixed-salary employee" do
      allow(staff).to receive(:attendance_paid?).and_return(false)
      expect(keys_for(staff, june)).to be_empty
    end
  end

  describe "paid more than earned" do
    it "flags advances above the month's net salary" do
      mark_present(staff, june, 30)
      advance(staff, 400_000, june + 10.days)

      flag = flags_for(staff, june).find { |f| f.key == :paid_more_than_earned }
      expect(flag.args).to include(paid_cents: 400_000, earned_cents: 300_000)
    end

    it "does not flag advances within the month's pay" do
      mark_present(staff, june, 30)
      advance(staff, 100_000, june + 10.days)
      expect(keys_for(staff, june)).to be_empty
    end

    it "uses the recorded advances once the month is recorded and paid out" do
      mark_present(staff, june, 30)
      advance(staff, 100_000, june + 10.days)
      Accounting::FinalizePayrollService.new(staff, june, finalized_by: owner, treasury: treasury,
                                                          paid_on: june.end_of_month).call

      # The payout voucher itself is not an advance.
      expect(keys_for(staff, june)).to be_empty
    end
  end

  describe "changed after recording" do
    before do
      mark_present(staff, june, 30)
      Accounting::FinalizePayrollService.new(staff, june, finalized_by: owner, treasury: treasury,
                                                          paid_on: june.end_of_month).call
    end

    it "does not flag a month left as recorded" do
      expect(keys_for(staff, june)).to be_empty
    end

    # Recording locks the month's adjustments, so only a data fix gets here.
    it "flags a penalty that appears after recording" do
      PayrollAdjustment.new(user: staff, recorded_by: owner, kind: "penalty", unit_type: "fixed",
                            amount_cents: 10_000, payroll_month: june, happened_at: june).save!(validate: false)

      flag = flags_for(staff, june).find { |f| f.key == :changed_after_recording }
      expect(flag.args[:parts]).to eq([:penalties])
    end

    it "flags an attendance day removed after recording" do
      StaffAttendance.where(user: staff, date: june).destroy_all
      flag = flags_for(staff, june).find { |f| f.key == :changed_after_recording }
      expect(flag.args[:parts]).to eq([:attendance])
    end

    it "flags an advance paid after recording" do
      advance(staff, 50_000, june + 20.days)
      flag = flags_for(staff, june).find { |f| f.key == :changed_after_recording }
      expect(flag.args[:parts]).to eq([:advances])
    end

    it "does not flag a salary raise given later" do
      staff.update!(monthly_salary_cents: 500_000)
      expect(keys_for(staff, june)).to be_empty
    end
  end

  describe "big change against last month" do
    before do
      mark_present(staff, june, 30)
      Accounting::FinalizePayrollService.new(staff, june, finalized_by: owner).call
    end

    it "flags net salary moving 25% or more, as amber" do
      mark_present(staff, july, 15)

      flag = flags_for(staff, july).find { |f| f.key == :big_change }
      expect(flag.severity).to eq(:amber)
      expect(flag.args).to include(percent: -50, previous_cents: 300_000, previous_month: june)
    end

    it "does not flag a small change" do
      mark_present(staff, july, 28)
      expect(keys_for(staff, july)).not_to include(:big_change)
    end

    it "puts red flags before amber ones" do
      advance(staff, 400_000, july + 3.days)
      mark_present(staff, july, 15)

      expect(keys_for(staff, july)).to eq(%i[paid_more_than_earned big_change])
    end
  end
end
