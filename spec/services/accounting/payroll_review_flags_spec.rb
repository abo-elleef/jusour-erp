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

    it "does not flag recorded advances that no longer show as vouchers" do
      # Months recorded under the old advances table read 0 advances live.
      PayrollSnapshot.find_by!(user: staff, payroll_month: june).update_columns(advances_cents: 300_000)
      expect(keys_for(staff, june)).not_to include(:changed_after_recording)
    end

    it "does not flag a salary raise given later" do
      staff.update!(monthly_salary_cents: 500_000)
      expect(keys_for(staff, june)).to be_empty
    end
  end

  def adjustment(user, month, kind, cents, notes: nil)
    PayrollAdjustment.create!(user: user, recorded_by: owner, kind: kind, unit_type: "fixed",
                              amount_cents: cents, payroll_month: month, happened_at: month, notes: notes)
  end

  def flag(user, month, key) = flags_for(user, month).find { |f| f.key == key }

  describe "missing salary" do
    it "flags an employee with no base salary, as red" do
      staff.update!(monthly_salary_cents: 0)
      expect(flag(staff, june, :missing_salary)).to be_red
    end

    it "does not flag a normal salary" do
      mark_present(staff, june, 30)
      expect(keys_for(staff, june)).not_to include(:missing_salary)
    end
  end

  describe "worked but paid nothing" do
    it "flags working days with a zero net salary, and the waived penalties" do
      mark_present(staff, june, 5) # 50,000 earned
      adjustment(staff, june, "penalty", 60_000, notes: "Damage")

      expect(flag(staff, june, :zero_pay)).to be_red
      expect(flag(staff, june, :zero_pay).args[:days]).to eq(5)
      expect(flag(staff, june, :penalties_waived).args[:amount_cents]).to eq(10_000)
    end
  end

  describe "attendance above base salary" do
    it "flags attendance pay over the full monthly salary" do
      mark_present(staff, june, 29)
      StaffAttendance.create!(company: company, user: staff, recorded_by: owner, date: june + 29.days,
                              attendance_status: company.attendance_statuses.find_by!(code: "present_bonus"))

      # Full month plus one bonus day at 10,000 a day.
      expect(flag(staff, june, :attendance_above_base).args[:above_cents]).to eq(10_000)
    end

    it "does not flag a full month at the base salary" do
      mark_present(staff, june, 30)
      expect(keys_for(staff, june)).to be_empty
    end
  end

  describe "bonuses" do
    before { mark_present(staff, june, 30) }

    it "flags a bonus above 20% of the base salary" do
      adjustment(staff, june, "bonus", 70_000, notes: "Eid")

      expect(keys_for(staff, june)).to eq([:large_bonus])
      expect(flag(staff, june, :large_bonus).args[:percent]).to eq(23)
    end

    it "flags a bonus with no note" do
      adjustment(staff, june, "bonus", 10_000)

      expect(keys_for(staff, june)).to eq([:bonus_without_note])
      expect(flag(staff, june, :bonus_without_note).args[:count]).to eq(1)
    end

    it "does not flag a small bonus with a note" do
      adjustment(staff, june, "bonus", 10_000, notes: "Good month")
      expect(keys_for(staff, june)).to be_empty
    end
  end

  describe "large penalties" do
    it "flags penalties above 20% of the base salary" do
      mark_present(staff, june, 30)
      adjustment(staff, june, "penalty", 70_000, notes: "Damage")

      expect(keys_for(staff, june)).to eq([:large_penalties])
    end
  end

  describe "joined or left this month" do
    it "flags a start date inside the month" do
      staff.update!(employment_start_on: june + 14.days)
      expect(flag(staff, june, :joined_this_month).args[:date]).to eq(june + 14.days)
    end

    it "does not flag a start on the 1st, a full month" do
      staff.update!(employment_start_on: june)
      expect(keys_for(staff, june)).not_to include(:joined_this_month)
    end

    it "flags an end date inside the month" do
      staff.update!(employment_end_on: june + 19.days)
      expect(flag(staff, june, :left_this_month).args[:date]).to eq(june + 19.days)
    end

    it "does not flag the months around them" do
      staff.update!(employment_end_on: june + 19.days)
      mark_present(staff, Date.new(2026, 5, 1), 31)
      expect(keys_for(staff, Date.new(2026, 5, 1))).not_to include(:joined_this_month, :left_this_month)
    end
  end

  describe "old debt" do
    it "flags money owed from before the month, not this month's own advance" do
      advance(staff, 100_000, Date.new(2026, 5, 10))
      mark_present(staff, june, 30)

      expect(flag(staff, june, :old_debt).args[:amount_cents]).to eq(100_000)
      expect(keys_for(staff, Date.new(2026, 5, 1))).not_to include(:old_debt)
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
