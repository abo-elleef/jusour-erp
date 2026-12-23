# frozen_string_literal: true

require "rails_helper"

RSpec.describe Accounting::MergeCategories do
  let(:company) { create(:company) }
  let(:owner)   { create(:user, :owner, company: company) }
  let(:maadi)   { create(:location, company: company, name: "Maadi") }
  let(:zamalek) { create(:location, company: company, name: "Zamalek") }
  let(:cash) do
    Treasury.create!(name: "Cash", treasury_type: "cash_drawer", balance_cents: 1_000_000,
                     opening_balance_cents: 1_000_000, company: company)
  end
  let(:rent)   { category("Rent") }
  let(:rent_a) { category("Rent Maadi") }
  let(:rent_b) { category("Rent Zamalek") }

  before { Current.company = company }

  def category(name, **attrs) = ExpenseCategory.create!(name: name, category_type: "rent", company: company, **attrs)

  def expense(category, pounds, **attrs)
    Expense.create!(expense_category: category, user: owner, treasury: cash, description: "Rent", amount_cents: pounds * 100,
                    expense_date: Date.new(2026, 11, 1), company: company, **attrs)
  end

  def voucher(category, pounds)
    direction = category.is_a?(ExpenseCategory) ? "payment" : "receipt"
    Accounting::RecordVoucherService.new(direction: direction, treasury: cash, amount_cents: pounds * 100, user: owner,
                                         voucher_date: Date.new(2026, 11, 2), category: category, notes: "November").call
  end

  def merge(target, sources, **) = described_class.new(target: target, sources: sources, by: owner, **)
  def entry_of(record) = JournalEntry.for_source(record).first
  def balances = JournalEntryLine.joins(:journal_entry).group(:account_type).sum("debit_cents - credit_cents")

  it "moves the records, their ledger lines and gives each its branch" do
    a = expense(rent_a, 100)
    b = expense(rent_b, 200)
    own = expense(rent, 50)
    before = balances
    treasury = cash.reload.balance_cents

    moved = merge(rent, [rent_a, rent_b], branches: { rent_a.id => maadi.id, rent_b.id => zamalek.id }).call

    expect(moved).to eq(2)
    expect([a, b, own].map { |e| e.reload.expense_category_id }.uniq).to eq([rent.id])
    expect([a, b, own].map { |e| e.location_id }).to eq([maadi.id, zamalek.id, nil])
    expect([a, b, own].map { |e| entry_of(e).location_id }).to eq([maadi.id, zamalek.id, nil])
    lines = JournalEntryLine.where(account_type: "expense")
    expect(lines.pluck(:account_code, :account_name).uniq).to eq([[rent.account_code, "Rent"]])
    expect(entry_of(a).description).to end_with("Rent").and satisfy { |text| text.exclude?("Maadi") }
    expect(balances).to eq(before)
    expect(cash.reload.balance_cents).to eq(treasury)
    expect(ExpenseCategory.where(id: [rent_a.id, rent_b.id])).to be_empty
  end

  it "never changes a branch that is already set" do
    set = expense(rent_a, 100, location: zamalek)
    merge(rent, [rent_a], branches: { rent_a.id => maadi.id }).call
    expect(set.reload.location_id).to eq(zamalek.id)
    expect(entry_of(set).location_id).to eq(zamalek.id)
  end

  it "gives the kept category's own records its branch, and only those" do
    own = expense(rent_a, 100)
    joined = expense(rent_b, 200)
    merge(rent_a, [rent_b], branches: { rent_a.id => maadi.id }, name: "Rent").call
    expect(own.reload.location_id).to eq(maadi.id)
    expect(joined.reload.location_id).to be_nil
  end

  it "renames the kept one, even to a merged one's name, on past entries too" do
    own = expense(rent_a, 100)
    joined = expense(rent, 200)
    merge(rent_a, [rent], name: "Rent").call
    expect(rent_a.reload.name).to eq("Rent")
    expect(JournalEntryLine.where(account_code: rent_a.account_code).pluck(:account_name).uniq).to eq(["Rent"])
    expect([own, joined].map { |e| entry_of(e).description }.uniq.size).to eq(1)
  end

  it "moves vouchers paid straight to a category, with their entry" do
    paid = voucher(rent_a, 300)
    merge(rent, [rent_a], branches: { rent_a.id => maadi.id }).call
    expect(paid.reload).to have_attributes(expense_category_id: rent.id, location_id: maadi.id)
    expect(entry_of(paid).location_id).to eq(maadi.id)
    expect(entry_of(paid).lines.map(&:account_code)).to include(rent.account_code)
    expect(ExpenseMovement.where(expense_category_id: rent.id).sum(:amount_cents)).to eq(30_000)
  end

  it "adds up budgets of the same month and keeps the others" do
    [[rent, 11, 10], [rent_a, 11, 5], [rent_a, 12, 7]].each do |cat, month, pounds|
      Budget.create!(expense_category: cat, year: 2026, month: month, amount_cents: pounds * 100, company: company)
    end
    merge(rent, [rent_a]).call
    expect(rent.budgets.order(:month).pluck(:month, :amount_cents)).to eq([[11, 1500], [12, 700]])
  end

  it "keeps what came from where in the audit log" do
    moved = expense(rent_a, 100)
    merge(rent, [rent_a], branches: { rent_a.id => maadi.id }).call
    snapshot = AuditLogEntry.find_by(action: "expense_category.merge", record_id: rent.id).changes_snapshot
    expect(snapshot["merged_categories"]).to eq("Rent Maadi")
    expect(snapshot["merged_records"]).to eq("Rent Maadi" => { "Expense" => [moved.id], "Voucher" => [] })
    expect(snapshot["given_branch"][rent_a.id]).to eq("Expense" => [moved.id], "Voucher" => [])
  end

  describe "income" do
    let!(:sales) { IncomeCategory.create!(name: "Closings", category_type: "sales", company: company) }
    let!(:other) { IncomeCategory.create!(name: "Other", category_type: "other", company: company) }

    it "leaves the app's own sales entries on the code they share" do
      expect(sales.account_code).to eq(Accounting::SystemAccount::SALES_REVENUE.code)
      income = Income.create!(income_category: sales, user: owner, treasury: cash, description: "Day", amount_cents: 5_000,
                              income_date: Date.new(2026, 11, 1), company: company)
      day = JournalEntry.create!(company: company, created_by: owner, date: Date.new(2026, 11, 1), entry_number: "JE-X",
                                 description: "Sales", entry_type: "auto", source_record: maadi, lines_attributes: [
                                   { account_code: cash.account_code, account_name: "Cash", account_type: "asset", debit_cents: 900, credit_cents: 0 },
                                   { account_code: 4001, account_name: "Sales revenue", account_type: "revenue", debit_cents: 0, credit_cents: 900 }
                                 ])

      merge(other, [sales]).call

      expect(income.reload.income_category_id).to eq(other.id)
      expect(entry_of(income).lines.map(&:account_code)).to include(other.account_code)
      expect(day.reload.lines.map(&:account_code)).to include(4001)
    end

    it "is not kept when its account is shared with sales" do
      expect(merge(sales, [other]).refusal).to include("Closings")
    end
  end

  describe "refusals change nothing" do
    def refused(target, sources, **)
      expect { merge(target, sources, **).call }.to raise_error(described_class::Error)
      expect(ExpenseCategory.where(id: [target, *sources].compact.map(&:id)).count).to eq([target, *sources].compact.size)
    end

    it "refuses too few, system categories, a used name, another company's branch" do
      other_company_branch = Current.set(company: create(:company)) { create(:location, company: Current.company) }
      category("Fuel")
      refused(rent, [])
      refused(rent, [category("COGS", system_managed: true)])
      refused(rent, [rent_a], name: "Fuel")
      refused(rent, [rent_a], branches: { rent_a.id => other_company_branch.id })
    end

    it "refuses an expense category with an income one" do
      income = IncomeCategory.create!(name: "Other", category_type: "other", company: company)
      expect(merge(rent, [income]).refusal).to be_present
    end

    it "refuses to mix a drawer shortage category with an ordinary one" do
      maadi.update!(cash_short_expense_category: rent_a)
      zamalek.update!(cash_short_expense_category: rent_b)
      refused(rent, [rent_a])
      merge(rent_a, [rent_b]).call
      expect(zamalek.reload.cash_short_expense_category_id).to eq(rent_a.id)
    end
  end
end
