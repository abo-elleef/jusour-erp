# frozen_string_literal: true

require "rails_helper"

RSpec.describe Accounting::ChartOfAccountsService do
  let(:user) { create(:user) }

  # Creates a JournalEntry with a single debit line on the given account code.
  def create_expense_je(code:, amount_cents:, date:)
    entry = JournalEntry.create!(
      company: Current.company,
      created_by: user,
      entry_number: JournalEntry.next_entry_number(Current.company.id),
      date: date,
      description: "Test JE #{code} #{date}",
      entry_type: "auto"
    )
    entry.lines.create!(
      account_code: code,
      account_name: "Test Account",
      account_type: "expense",
      debit_cents: amount_cents,
      credit_cents: 0
    )
    entry.lines.create!(
      account_code: 9999,
      account_name: "Offset",
      account_type: "equity",
      debit_cents: 0,
      credit_cents: amount_cents
    )
  end

  # ── Fixed expenses MUST be date-filtered ────────────────────────────

  describe "#fixed_expense_lines date filtering" do
    let(:salary_code) { Accounting::JournalEntryService::SALARY_CODE }
    let(:advance_code) { Accounting::JournalEntryService::ADVANCE_CODE }
    let(:wages_code) { Accounting::ChartOfAccountsService::WAGES_SUMMARY_CODE }

    before do
      create_expense_je(code: salary_code, amount_cents: 30_000, date: Date.new(2025, 1, 15))
      create_expense_je(code: salary_code, amount_cents: 30_000, date: Date.new(2025, 3, 15))
      create_expense_je(code: advance_code, amount_cents: 5_000,  date: Date.new(2025, 2, 1))
    end

    # Salary and advances posted to the old pooled codes (history, from before
    # every employee had their own account) collapse into one "Wages and
    # salaries" line alongside anything posted to an employee's own account —
    # see ChartOfAccountsService#wages_expense_line and POOLED_WAGES_CODES.
    it "returns only entries within the date range" do
      coa = described_class.new(start_date: Date.new(2025, 1, 1), end_date: Date.new(2025, 1, 31))
      wages_line = coa.fixed_expense_lines.find { |l| l.code == wages_code }

      expect(wages_line).not_to be_nil
      expect(wages_line.balance_cents).to eq(30_000)
    end

    it "sums entries across a wider range" do
      coa = described_class.new(start_date: Date.new(2025, 1, 1), end_date: Date.new(2025, 12, 31))
      wages_line = coa.fixed_expense_lines.find { |l| l.code == wages_code }

      expect(wages_line.balance_cents).to eq(65_000)
    end

    it "omits accounts with zero total for the period" do
      coa = described_class.new(start_date: Date.new(2024, 1, 1), end_date: Date.new(2024, 12, 31))

      expect(coa.fixed_expense_lines).to be_empty
    end

    it "does not bleed across date boundaries" do
      jan_coa = described_class.new(start_date: Date.new(2025, 1, 1), end_date: Date.new(2025, 1, 31))
      mar_coa = described_class.new(start_date: Date.new(2025, 3, 1), end_date: Date.new(2025, 3, 31))

      jan_wages = jan_coa.fixed_expense_lines.find { |l| l.code == wages_code }
      mar_wages = mar_coa.fixed_expense_lines.find { |l| l.code == wages_code }

      expect(jan_wages.balance_cents).to eq(30_000)
      expect(mar_wages.balance_cents).to eq(30_000)
    end

    it "feeds into net_income correctly" do
      coa_jan = described_class.new(start_date: Date.new(2025, 1, 1), end_date: Date.new(2025, 1, 31))
      coa_all = described_class.new(start_date: Date.new(2025, 1, 1), end_date: Date.new(2025, 12, 31))

      # More expense months → higher total expenses → lower (more negative) net income
      expect(coa_all.total_expenses_cents).to be > coa_jan.total_expenses_cents
    end
  end

  # ── Revenue is also date-filtered ───────────────────────────────────

  describe "#revenue_lines date filtering" do
    let!(:cash) do
      Treasury.create!(name: "Cash", treasury_type: "cash_drawer",
                       balance_cents: 0, opening_balance_cents: 0,
                       company: Current.company)
    end
    let!(:category) { IncomeCategory.create!(name: "Sales", category_type: "sales", company: Current.company, position: 1) }

    before do
      Income.create!(income_category: category, user: user, treasury: cash,
                     description: "Jan", amount_cents: 10_000,
                     income_date: Date.new(2025, 1, 10), recurrence: "one_time",
                     company: Current.company)
      Income.create!(income_category: category, user: user, treasury: cash,
                     description: "Mar", amount_cents: 20_000,
                     income_date: Date.new(2025, 3, 10), recurrence: "one_time",
                     company: Current.company)
    end

    it "sums only income within the range" do
      coa = described_class.new(start_date: Date.new(2025, 1, 1), end_date: Date.new(2025, 1, 31))
      expect(coa.total_revenue_cents).to eq(10_000)
    end

    it "sums all income in a wider range" do
      coa = described_class.new(start_date: Date.new(2025, 1, 1), end_date: Date.new(2025, 12, 31))
      expect(coa.total_revenue_cents).to eq(30_000)
    end
  end

  # ── Codes must be fixed per category, not derived from the date filter ──

  describe "stable account codes" do
    let!(:cash) do
      Treasury.create!(name: "Cash", treasury_type: "cash_drawer",
                       balance_cents: 0, opening_balance_cents: 0, company: Current.company)
    end
    let!(:alpha) { IncomeCategory.create!(name: "Alpha", category_type: "sales", company: Current.company) }
    let!(:beta)  { IncomeCategory.create!(name: "Beta", category_type: "services", company: Current.company) }

    def add_income(category, date, cents)
      Income.create!(income_category: category, user: user, treasury: cash,
                     description: "x", amount_cents: cents, income_date: date,
                     recurrence: "one_time", company: Current.company)
    end

    before do
      add_income(alpha, Date.new(2025, 1, 10), 10_000) # only in January
      add_income(beta,  Date.new(2025, 3, 10), 20_000) # only in March
    end

    it "shows each category's own stored code regardless of which categories have activity in the range" do
      jan = described_class.new(start_date: Date.new(2025, 1, 1), end_date: Date.new(2025, 1, 31))
      mar = described_class.new(start_date: Date.new(2025, 3, 1), end_date: Date.new(2025, 3, 31))

      # Alpha is the only revenue line in January, Beta the only one in March.
      expect(jan.revenue_lines.map(&:name)).to contain_exactly("Alpha")
      expect(mar.revenue_lines.map(&:name)).to contain_exactly("Beta")

      # Beta keeps its own code in March instead of collapsing to 4001 (the old bug).
      beta_line = mar.revenue_lines.first
      expect(beta_line.code).to eq(beta.account_code)
      expect(beta_line.code).not_to eq(4001)
      expect(alpha.account_code).not_to eq(beta.account_code)
    end

    it "matches the code the auto-posted journal entry stamps for the same category" do
      income = add_income(alpha, Date.new(2025, 6, 1), 5_000)
      revenue_line = JournalEntry.for_source(income).first.lines.find { |l| l.account_type == "revenue" }
      expect(revenue_line.account_code).to eq(alpha.account_code)
    end
  end
end
