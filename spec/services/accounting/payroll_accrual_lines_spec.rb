# frozen_string_literal: true

require "rails_helper"

# The month's payroll entry posts salary, bonuses and penalties to the
# employee's account as separate lines, so the statement shows them apart.
# The expense side stays one net Salaries line, and the account moves by
# exactly net pay, as before.
RSpec.describe "Payroll accrual split into salary, bonus and penalty lines" do
  include ActiveSupport::Testing::TimeHelpers

  let(:company) { create(:company) }
  let(:owner)   { create(:user, :owner, company: company) }
  let(:staff)   { create(:user, company: company, role: "cashier", monthly_salary_cents: 300_000) }
  let(:safe) do
    Treasury.create!(company: company, name: "Safe", treasury_type: "safe",
                     opening_balance_cents: 1_000_000, balance_cents: 1_000_000)
  end
  let(:month) { Date.new(2026, 6, 1) }

  before { Current.company = company }
  around { |example| travel_to(Time.zone.local(2026, 6, 20, 10)) { example.run } }

  def adjustment!(kind, cents)
    PayrollAdjustment.create!(user: staff, recorded_by: owner, kind: kind, unit_type: "fixed",
                              amount_cents: cents, payroll_month: month, happened_at: month)
  end

  def advance!(cents)
    Accounting::RecordVoucherService.new(
      direction: Voucher::PAYMENT, treasury: safe, user: owner, amount_cents: cents,
      voucher_date: Date.new(2026, 6, 10), party_type: "User", party_id: staff.id
    ).call
  end

  def finalize!
    Accounting::FinalizePayrollService.new(staff, month, finalized_by: owner).call
  end

  def accrual
    snapshot = PayrollSnapshot.find_by!(user: staff, payroll_month: month)
    JournalEntry.find_by!(source_record: snapshot)
  end

  def note(key, **args) = I18n.t("accounting.journal_entries.auto.payroll_lines.#{key}", **args)

  def employee_lines
    accrual.lines.where(account_code: staff.account_code).order(:debit_cents, credit_cents: :desc)
  end

  it "posts salary, bonus and penalty as separate employee lines that net to net pay" do
    adjustment!("bonus", 20_000)
    adjustment!("penalty", 5_000)
    finalize!

    lines = employee_lines.map { |l| [l.notes, l.debit_cents, l.credit_cents] }
    expect(lines).to eq([
      [note(:salary), 0, 300_000],
      [note(:bonuses), 0, 20_000],
      [note(:penalties), 5_000, 0]
    ])

    salaries = accrual.lines.where(account_code: Accounting::SystemAccount::SALARIES.to_account.code)
    expect(salaries.sum(:debit_cents)).to eq(315_000)
    expect(salaries.sum(:credit_cents)).to eq(0)
    expect(staff.staff_balance_cents).to eq(315_000)
  end

  it "posts only the penalties applied, and says how much was waived" do
    advance!(290_000)
    adjustment!("penalty", 30_000)
    finalize!

    penalty = employee_lines.find_by!(debit_cents: 10_000)
    expect(penalty.notes).to eq("#{note(:penalties)} #{note(:penalties_waived, amount: "200.00")}")
    expect(employee_lines.sum(:credit_cents) - employee_lines.sum(:debit_cents)).to eq(290_000)
  end

  it "keeps a single line when there are no bonuses or penalties" do
    finalize!

    expect(employee_lines.map { |l| [l.notes, l.credit_cents] }).to eq([[note(:salary), 300_000]])
  end
end
