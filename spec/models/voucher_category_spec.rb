# frozen_string_literal: true

require "rails_helper"

# One voucher as the whole record of a cost or an income: straight to its
# category, with no expense or income behind it.
RSpec.describe VoucherCategory do
  let(:company) { create(:company) }
  let(:user)    { create(:user, company: company) }
  let(:branch)  { create(:location, company: company) }
  let(:cash) do
    Treasury.create!(name: "Cash", treasury_type: "cash_drawer", balance_cents: 100_000,
                     opening_balance_cents: 100_000, company: company)
  end
  let(:rent) { ExpenseCategory.create!(name: "Rent", category_type: "rent", position: 1, company: company) }
  let(:catering) { IncomeCategory.create!(name: "Catering", category_type: "catering", position: 1, company: company) }

  before { Current.company = company }

  def record(direction: Voucher::PAYMENT, category: rent, **attrs)
    Accounting::RecordVoucherService.new(
      direction: direction, treasury: cash, user: user, amount_cents: 30_000, category: category,
      notes: "October", voucher_date: Date.new(2026, 10, 1), **attrs
    ).call
  end

  def legs(source)
    JournalEntry.for_source(source).sole.lines.map { |l| [l.account_code, l.debit_cents, l.credit_cents] }
  end

  describe "posting" do
    it "charges the category and takes the cash in one entry" do
      voucher = record(location_id: branch.id)

      expect(legs(voucher)).to contain_exactly([rent.account_code, 30_000, 0], [cash.account_code, 0, 30_000])
      expect(JournalEntry.for_source(voucher).sole).to have_attributes(location_id: branch.id,
                                                                       date: Date.new(2026, 10, 1))
      expect(cash.reload.balance_cents).to eq(70_000)
      expect(voucher).to have_attributes(direct?: true, unallocated_cents: 0)
    end

    it "credits an income category on a receipt" do
      voucher = record(direction: Voucher::RECEIPT, category: catering)

      expect(legs(voucher)).to contain_exactly([cash.account_code, 30_000, 0], [catering.account_code, 0, 30_000])
      expect(cash.reload.balance_cents).to eq(130_000)
    end

    it "leaves the same balances and profit as an expense paid on the spot" do
      totals = lambda do
        coa = Accounting::ChartOfAccountsService.new(start_date: Date.new(2026, 10, 1), end_date: Date.new(2026, 10, 31))
        branch_coa = Accounting::ChartOfAccountsService.new(start_date: Date.new(2026, 10, 1),
                                                            end_date: Date.new(2026, 10, 31), location: branch)
        flow = Accounting::CashFlowService.new(start_date: Date.new(2026, 10, 1), end_date: Date.new(2026, 10, 31))
        [coa.net_income_cents, coa.total_other_expense_cents, branch_coa.total_other_expense_cents,
         flow.net_change_cents, cash.reload.balance_cents]
      end
      expense = Expense.create!(expense_category: rent, user: user, company: company, treasury: cash, location: branch,
                                description: "October", amount_cents: 30_000, expense_date: Date.new(2026, 10, 1))
      as_expense = totals.call
      expense.destroy!
      record(location_id: branch.id)

      expect(totals.call).to eq(as_expense)
      expect(as_expense).to eq([-30_000, 30_000, 30_000, -30_000, 70_000])
    end
  end

  describe "voiding" do
    it "gives back the cash and the cost, and still says what it was for" do
      voucher = record(location_id: branch.id)
      # Compulsory or system-owned since: neither may stop the void.
      rent.update!(requires_location: true, system_managed: true)
      voucher.reload.void_by_hand!(user: user)

      expect(cash.reload.balance_cents).to eq(100_000)
      expect(JournalEntry.for_source(voucher)).to be_empty
      expect(voucher.reload).to have_attributes(voided?: true, category: rent, location: branch)
    end
  end

  describe "what it refuses" do
    def refusal(**attrs)
      record(**attrs)
      nil
    rescue Accounting::RecordVoucherService::Error, ActiveRecord::RecordInvalid => e
      e.message
    end

    def text(key) = I18n.t("accounting.vouchers.errors.#{key}")

    it "a category of the wrong side, the system's, or another company's" do
      system = ExpenseCategory.create!(name: "Vendor purchases", category_type: "cogs", position: 2,
                                       system_managed: true, company: company)
      other = create(:company)
      foreign = ExpenseCategory.new(name: "Theirs", category_type: "rent", position: 1, company: other).tap(&:save!)

      expect(refusal(category: catering)).to include(text(:category_invalid))
      expect(refusal(category: rent, direction: Voucher::RECEIPT)).to include(text(:category_invalid))
      expect(refusal(category: system)).to include(text(:category_invalid))
      expect(refusal(category: foreign)).to include(text(:category_invalid))
      expect(cash.reload.balance_cents).to eq(100_000)
    end

    it "a system party, so payroll never counts rent as pay" do
      expect(refusal(party_type: "User", party_id: user.id)).to include(text(:category_no_party))
      expect(Voucher.for_staff_month(Date.new(2026, 10, 1))).to be_empty
    end

    it "settling a document too" do
      expense = Expense.create!(expense_category: rent, user: user, company: company, description: "Bill",
                                amount_cents: 10_000, expense_date: Date.new(2026, 10, 1))
      expect(refusal(allocations: [{ settles: expense, amount_cents: 10_000 }])).to eq(text(:category_settles_nothing))
    end

    it "no note of what it was for" do
      expect(refusal(notes: " ")).to be_present
    end

    it "no branch when the category needs one, and another company's branch" do
      rent.update!(requires_location: true)
      foreign = create(:location, company: create(:company))

      expect(refusal).to include(I18n.t("activerecord.errors.messages.required_by_category"))
      expect(refusal(location_id: foreign.id)).to be_present
      expect(refusal(location_id: branch.id)).to be_nil
    end

    it "a branch on a voucher that has no category" do
      expect(refusal(category: nil, location_id: branch.id)).to be_present
    end
  end

  it "keeps its category and its branch from being deleted" do
    record(location_id: branch.id)

    expect(rent.reload.destroy).to be(false)
    expect(branch.reload.destroy).to be(false)
  end
end
