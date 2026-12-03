# frozen_string_literal: true

require "rails_helper"

# An expense or income can belong to one branch; empty is the whole company.
# The branch travels onto its journal entry, and every branch figure is read
# from there — so branches plus "whole company" always add up to the company.
RSpec.describe "Branch on expenses and incomes" do
  let(:company) { Current.company }
  let(:user)    { create(:user, :owner, company: company) }
  let(:cash) do
    Treasury.create!(name: "Cash", treasury_type: "cash_drawer", balance_cents: 1_000_000,
                     opening_balance_cents: 1_000_000, company: company)
  end
  let(:rent)     { ExpenseCategory.create!(name: "Rent", category_type: "rent", company: company) }
  let(:catering) { IncomeCategory.create!(name: "Catering", category_type: "catering", company: company) }
  let(:branch_a) { create(:location, name: "Maadi") }
  let(:branch_b) { create(:location, name: "Zamalek") }
  let(:kitchen)  { create(:location, :central_kitchen) }

  def expense!(amount_cents, location: nil, category: rent, **attrs)
    Expense.create!(expense_category: category, user: user, company: company, treasury: cash,
                    description: "Rent", amount_cents: amount_cents, expense_date: Date.current,
                    location: location, **attrs)
  end

  def income!(amount_cents, location: nil)
    Income.create!(income_category: catering, user: user, company: company, treasury: cash,
                   description: "Catering", amount_cents: amount_cents, income_date: Date.current,
                   location: location)
  end

  def entry_for(record) = JournalEntry.for_source(record).first

  describe "posting" do
    it "puts the expense's branch on its journal entry" do
      expense = expense!(5_000, location: branch_a)

      expect(entry_for(expense).location_id).to eq(branch_a.id)
    end

    it "leaves a whole-company expense's entry without a branch" do
      expect(entry_for(expense!(5_000)).location_id).to be_nil
    end

    it "moves the entry when the branch is changed, and back to company-wide when cleared" do
      expense = expense!(5_000, location: branch_a)

      expense.update!(location: branch_b)
      expect(entry_for(expense).location_id).to eq(branch_b.id)

      expense.update!(location: nil)
      expect(entry_for(expense).location_id).to be_nil
    end

    it "keeps the voucher that pays it company-wide: cash has no branch" do
      expense = expense!(5_000, location: branch_a)
      voucher = expense.payment_allocations.first&.payment

      expect(voucher).to be_present
      expect(entry_for(voucher).location_id).to be_nil
    end

    it "puts an income's branch on its entry" do
      expect(entry_for(income!(8_000, location: kitchen)).location_id).to eq(kitchen.id)
    end

    it "gives an automatic document the branch of the thing it was written for" do
      expense = Expense.create!(expense_category: rent, user: user, company: company,
                                description: "Cost of sales", amount_cents: 1_000,
                                expense_date: Date.current, is_auto_generated: true,
                                source_record: branch_a)

      expect(expense.location_id).to eq(branch_a.id)
    end
  end

  describe "validation" do
    it "refuses a branch from another company" do
      other = Company.create!(name: "Other Co", slug: "other-co-#{SecureRandom.hex(3)}")
      foreign = Location.unscoped.create!(company: other, name: "Theirs", slug: "theirs", location_type: "branch")

      expense = Expense.new(expense_category: rent, user: user, company: company, description: "x",
                            amount_cents: 100, expense_date: Date.current, location_id: foreign.id)

      expect(expense).not_to be_valid
      expect(expense.errors[:location_id]).to be_present
    end

    it "requires a branch when the category says so" do
      rent.update!(requires_location: true)
      expense = Expense.new(expense_category: rent, user: user, company: company, description: "x",
                            amount_cents: 100, expense_date: Date.current)

      expect(expense).not_to be_valid
      expect(expense.errors.details[:location_id]).to include(error: :required_by_category)

      expense.location = branch_a
      expect(expense).to be_valid
    end

    it "never blocks an automatic document on that rule" do
      rent.update!(requires_location: true)
      expense = Expense.new(expense_category: rent, user: user, company: company, description: "x",
                            amount_cents: 100, expense_date: Date.current, is_auto_generated: true)

      expect(expense).to be_valid
    end
  end

  describe "P&L by branch" do
    before do
      income!(50_000, location: branch_a)
      income!(20_000, location: branch_b)
      expense!(12_000, location: branch_a)
      expense!(9_000, location: branch_b)
      expense!(30_000) # head office rent — whole company
      expense!(4_000, location: kitchen)
    end

    let(:report) do
      Accounting::BranchProfitLossService.new(start_date: Date.current.beginning_of_month,
                                              end_date: Date.current.end_of_month)
    end
    let(:pnl) do
      Accounting::ChartOfAccountsService.new(start_date: Date.current.beginning_of_month,
                                             end_date: Date.current.end_of_month)
    end

    it "gives each branch only its own figures" do
      maadi = report.columns.find { |c| c.key == branch_a.id }

      expect(maadi.revenue_cents).to eq(50_000)
      expect(maadi.operating_expenses_cents).to eq(12_000)
      expect(maadi.net_profit_cents).to eq(38_000)
    end

    it "puts what has no branch in the whole-company column" do
      company_wide = report.columns.find(&:company_wide?)

      expect(company_wide.operating_expenses_cents).to eq(30_000)
      expect(company_wide.revenue_cents).to eq(0)
    end

    it "adds up, column by column, to the P&L's own figures" do
      parts = report.columns.reject(&:total?)

      expect(parts.sum(&:revenue_cents)).to eq(pnl.total_revenue_cents)
      expect(parts.sum(&:operating_expenses_cents)).to eq(pnl.total_operating_expenses_cents)
      expect(parts.sum(&:net_profit_cents)).to eq(report.total_column.net_profit_cents)
      expect(report.total_column.net_profit_cents).to eq(70_000 - 55_000)
    end

    it "agrees row by row, so no account is split differently" do
      parts = report.columns.reject(&:total?)

      report.other_expense_rows.each do |row|
        expect(parts.sum { |c| c.amount_for(:other, row.code) })
          .to eq(report.total_column.amount_for(:other, row.code))
      end
    end

    it "counts a manual journal entry on a branch for that branch" do
      entry = JournalEntry.create!(company: company, created_by: user, location: branch_b,
                                   entry_number: JournalEntry.next_entry_number(company.id),
                                   date: Date.current, description: "Accrual", entry_type: "manual",
                                   lines_attributes: [
                                     { account_code: rent.account_code, account_name: "Rent",
                                       account_type: "expense", debit_cents: 1_000, credit_cents: 0 },
                                     { account_code: 2300, account_name: "Accrued",
                                       account_type: "liability", debit_cents: 0, credit_cents: 1_000 }
                                   ])

      zamalek = report.columns.find { |c| c.key == branch_b.id }
      expect(entry.location_id).to eq(branch_b.id)
      expect(zamalek.operating_expenses_cents).to eq(10_000)
    end

    it "keeps the stock change in the whole-company column so gross profit still matches" do
      report = Accounting::BranchProfitLossService.new(
        start_date: Date.current.beginning_of_month, end_date: Date.current.end_of_month,
        opening_stock_cents: 7_000, closing_stock_cents: 2_000
      )

      expect(report.columns.find(&:company_wide?).stock_change_cents).to eq(5_000)
      expect(report.columns.select(&:location).map(&:stock_change_cents)).to all(eq(0))
      expect(report.columns.reject(&:total?).sum(&:gross_profit_cents))
        .to eq(report.total_column.gross_profit_cents)
    end
  end

  describe "category analysis" do
    it "narrows to one branch, or to the whole-company rows" do
      expense!(12_000, location: branch_a)
      expense!(30_000)
      range = { start_date: Date.current.beginning_of_month, end_date: Date.current.end_of_month, kind: "expense" }

      maadi = Accounting::CategoryAnalysisService.new(**range, location_id: branch_a.id).call
      company_wide = Accounting::CategoryAnalysisService.new(**range, location_id: JournalEntry::COMPANY_WIDE).call
      all = Accounting::CategoryAnalysisService.new(**range).call

      expect(maadi.expense_cents).to eq(12_000)
      expect(company_wide.expense_cents).to eq(30_000)
      expect(all.expense_cents).to eq(42_000)
    end
  end
end
