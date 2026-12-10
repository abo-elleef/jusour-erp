# frozen_string_literal: true

require "rails_helper"

# The preload must give exactly what the per-employee queries give: every
# figure, for finalized and live months, with the month before and after
# carrying activity that must be left out.
RSpec.describe Accounting::MonthlyPayrollPrefetch do
  include ActiveSupport::Testing::TimeHelpers

  let(:company) { create(:company) }
  let(:owner) { create(:user, :owner, company: company) }
  let(:treasury) do
    Treasury.create!(company: company, name: "Safe", treasury_type: "safe",
                     opening_balance_cents: 5_000_000, balance_cents: 5_000_000)
  end
  let(:october) { Date.new(2026, 10, 1) }
  let(:finalized) { create(:user, company: company, role: "cashier", monthly_salary_cents: 300_000, pin: "1111") }
  let(:live) { create(:user, company: company, role: "cashier", monthly_salary_cents: 240_000, pin: "2222") }
  let(:salary_only) { create(:user, company: company, role: "cashier", monthly_salary_cents: 150_000, pin: "3333") }
  let(:unpaid) { create(:user, company: company, role: "cashier", monthly_salary_cents: 0, pin: "4444") }
  let(:staff) { [finalized, live, salary_only, unpaid] }

  FIELDS = Accounting::MonthlyPayrollService::Result.members - %i[adjustments payments calculated snapshot user]

  def flat(result)
    return nil if result.nil?

    FIELDS.to_h { |f| [f, result.public_send(f)] }.merge(
      user_id: result.user.id, snapshot_id: result.snapshot&.id,
      adjustment_ids: result.adjustments.map(&:id), payment_ids: result.payments.map(&:id),
      calculated: flat(result.calculated)
    )
  end

  def voucher(user, direction, cents, on)
    Accounting::RecordVoucherService.new(direction: direction, treasury: treasury, user: owner, amount_cents: cents,
                                         voucher_date: on, party_type: "User", party_id: user.id).call
  end

  def manual_entry(user, on, debit:, credit: 0)
    entry = JournalEntry.create!(company: company, created_by: owner, date: on, description: "Manual",
                                 entry_number: "JE-#{SecureRandom.hex(4)}")
    entry.lines.create!(account_code: user.wages_account_code, account_name: user.name, account_type: "liability",
                        debit_cents: debit, credit_cents: credit)
  end

  def staff_meal(user, cents, at)
    order = create(:order, user: owner, company: company, status: "completed", staff_meal_user_id: user.id)
    create(:payment, order: order, amount_cents: cents, status: "completed", payment_method: "staff_deduction",
                     processed_by_user: owner, created_at: at)
  end

  def adjustment(user, kind, cents, on)
    PayrollAdjustment.create!(user: user, recorded_by: owner, kind: kind, unit_type: "fixed",
                              amount_cents: cents, payroll_month: on.beginning_of_month, happened_at: on)
  end

  before do
    Current.company = company
    travel_to Time.zone.local(2026, 11, 5, 12)
    present = company.attendance_statuses.find_by!(code: "present")

    [finalized, live].each do |user|
      12.times do |i|
        StaffAttendance.create!(company: company, user: user, recorded_by: owner,
                                attendance_status: present, date: october + i.days)
      end
      StaffAttendance.create!(company: company, user: user, recorded_by: owner,
                              attendance_status: present, date: october.next_month)
      adjustment(user, "penalty", 7_000, october + 3.days)
      adjustment(user, "bonus", 4_000, october + 4.days)
      adjustment(user, "bonus", 9_999, october.next_month + 1.day)
      staff_meal(user, 2_500, Time.zone.local(2026, 10, 15, 13))
      staff_meal(user, 1_111, Time.zone.local(2026, 11, 2, 13))
      voucher(user, Voucher::PAYMENT, 50_000, october + 9.days)
      voucher(user, Voucher::RECEIPT, 6_000, october + 10.days)
      voucher(user, Voucher::PAYMENT, 33_000, october + 11.days).update_columns(voided_at: Time.current)
      voucher(user, Voucher::PAYMENT, 20_000, october.prev_month + 5.days)
      manual_entry(user, october + 20.days, debit: 3_000)
      manual_entry(user, october.prev_month + 2.days, debit: 0, credit: 8_000)
      manual_entry(user, october.next_month + 1.day, debit: 4_400)
    end

    # Finalized and paid on 3 November: a late payout, counted in October.
    Accounting::FinalizePayrollService.new(finalized, october, finalized_by: owner,
                                           treasury: treasury, paid_on: Date.new(2026, 11, 3)).call
  end

  after { travel_back }

  it "gives every employee exactly the per-employee figures" do
    prefetch = described_class.new(staff, october)

    staff.each do |user|
      expected = flat(Accounting::MonthlyPayrollService.new(user, october).call)
      expect(flat(Accounting::MonthlyPayrollService.new(user, october, prefetch: prefetch).call)).to eq(expected)
    end
  end

  it "exercises every figure (so the comparison above means something)" do
    prefetch = described_class.new(staff, october)
    live_row = Accounting::MonthlyPayrollService.new(live, october, prefetch: prefetch).call
    finalized_row = Accounting::MonthlyPayrollService.new(finalized, october, prefetch: prefetch).call

    expect(live_row.attendance_recorded).to be(true)
    expect([live_row.penalties_cents, live_row.bonuses_cents]).to eq([7_000, 4_000])
    expect(live_row.staff_meals_cents).to eq(2_500)
    expect(live_row.paid_cents).to eq(50_000 - 6_000 + 3_000)
    expect(live_row.balance_cents).not_to eq(0)
    expect(finalized_row.finalized).to be(true)
    expect(prefetch.month_end_balance_cents(finalized)).to eq(finalized.staff_month_end_balance_cents(october))
    expect(PayrollSnapshot.paid_late.for_month(october).where(user_id: finalized.id)).to exist
  end

  it "falls back to querying for an employee it didn't load" do
    prefetch = described_class.new([live], october)

    expected = flat(Accounting::MonthlyPayrollService.new(finalized, october).call)
    expect(flat(Accounting::MonthlyPayrollService.new(finalized, october, prefetch: prefetch).call)).to eq(expected)
  end

  it "keeps the staff payments report's query count flat as staff grow" do
    count_queries = lambda do
      count = 0
      subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") do |*, payload|
        count += 1 unless payload[:name] == "SCHEMA" || payload[:cached]
      end
      Accounting::StaffPaymentsReportService.new(october, users: User.all).rows
      ActiveSupport::Notifications.unsubscribe(subscriber)
      count
    end

    before = count_queries.call
    3.times { |i| create(:user, company: company, role: "cashier", monthly_salary_cents: 100_000, pin: "90#{i}0") }

    expect(count_queries.call).to eq(before)
  end
end
