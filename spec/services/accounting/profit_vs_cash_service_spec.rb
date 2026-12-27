# frozen_string_literal: true

require "rails_helper"

RSpec.describe Accounting::ProfitVsCashService do
  let(:company) { Current.company }
  let(:owner)   { create(:user, :owner, company: company) }
  let(:start_date) { Date.current.beginning_of_month }
  let(:end_date)   { Date.current.end_of_month }

  let!(:cash) do
    Treasury.create!(name: "Cash Drawer", treasury_type: "cash_drawer",
                     balance_cents: 0, opening_balance_cents: 0, company: company)
  end

  subject(:bridge) { described_class.new(start_date: start_date, end_date: end_date) }

  def journal(description:, date: Date.current, &block)
    entry = JournalEntry.create!(company: company, created_by: owner, date: date,
                                 description: description,
                                 entry_number: "JE-#{SecureRandom.hex(4)}")
    block.call(entry)
    entry
  end

  def post(entry, code:, name:, type:, debit: 0, credit: 0)
    entry.lines.create!(account_code: code, account_name: name, account_type: type,
                        debit_cents: debit, credit_cents: credit)
  end

  # Mirrors sync_je_treasuries!: an entry that moves cash also writes a
  # journal_entry transaction against the treasury, which is what makes the
  # measured cash movement agree with the ledger.
  def je_treasury_txn(entry, amount_cents:)
    TreasuryTransaction.create!(treasury: cash, user: owner, amount_cents: amount_cents,
                                kind: "journal_entry", description: entry.description,
                                occurred_on: entry.date, source_record: entry,
                                balance_after_cents: 0, company: company)
  end

  def treasury_txn(kind:, amount_cents:)
    TreasuryTransaction.create!(treasury: cash, user: owner, amount_cents: amount_cents,
                                kind: kind, description: kind, occurred_on: Date.current,
                                balance_after_cents: 0, company: company)
  end

  describe "the two ends" do
    before do
      journal(description: "Sales") { |e| post(e, code: 4001, name: "Sales", type: "revenue", credit: 1_000_00) }
      journal(description: "Purchases") { |e| post(e, code: 5100, name: "Purchases", type: "expense", debit: 400_00) }
      journal(description: "Rent") { |e| post(e, code: 5027, name: "Rent", type: "expense", debit: 100_00) }
    end

    it "computes net profit the same way the P&L page does" do
      # Revenue 1000 − COGS (0 + 400 − 0) − operating expenses 100 = 500.
      expect(bridge.net_profit_cents).to eq(500_00)
      expect(bridge.gross_profit_cents).to eq(600_00)
      expect(bridge.cogs_cents).to eq(400_00)
    end

    it "takes the cash figure from the cash flow statement itself" do
      treasury_txn(kind: "income", amount_cents: 1_000_00)
      treasury_txn(kind: "expense", amount_cents: -100_00)

      expect(bridge.cash_change_cents).to eq(
        Accounting::CashFlowService.new(start_date: start_date, end_date: end_date).net_change_cents
      )
    end
  end

  # Cash that moved with its entry: a journal line on the treasury and the
  # treasury's own movement, as every document writes them.
  def cash_leg(entry, amount_cents:)
    entry.lines.create!(account_code: cash.account_code, account_name: cash.name, account_type: "asset", treasury: cash,
                        debit_cents: [amount_cents, 0].max, credit_cents: [-amount_cents, 0].max)
    je_treasury_txn(entry, amount_cents: amount_cents)
  end

  def ledger_treasury(type)
    Treasury.create!(name: "Party #{type}", treasury_type: type, balance_cents: 0, opening_balance_cents: 0, company: company)
  end

  def party_leg(entry, treasury, type:, debit: 0, credit: 0)
    entry.lines.create!(account_code: treasury.account_code, account_name: treasury.name, account_type: type,
                        treasury: treasury, debit_cents: debit, credit_cents: credit)
  end

  describe "the reconciling lines" do
    def line(key)
      bridge.lines.find { |l| l.key == key }
    end

    it "charges stock bought but not sold against cash, not profit" do
      InventorySnapshot.create!(company: company, snapshot_date: start_date - 1, value_cents: 100_00)
      InventorySnapshot.create!(company: company, snapshot_date: end_date, value_cents: 250_00)

      expect(line(:inventory_build).amount_cents).to eq(-150_00)
      expect(line(:inventory_build).hint_values).to eq(opening: 100_00, closing: 250_00)
    end

    it "takes stock as unchanged when nothing was counted in the period" do
      InventorySnapshot.create!(company: company, snapshot_date: start_date - 1, value_cents: 100_00)

      expect(line(:inventory_build)).to be_nil
      expect(bridge.net_profit_cents).to eq(0)
      expect(bridge).to be_balanced
    end

    it "reads supplier debt from the supplier accounts, whatever paid it" do
      supplier = ledger_treasury("supplier_ap")
      journal(description: "Invoice") do |e|
        post(e, code: 5100, name: "Purchases", type: "expense", debit: 500_00)
        party_leg(e, supplier, type: "liability", credit: 500_00)
      end
      journal(description: "Voucher") do |e|
        party_leg(e, supplier, type: "liability", debit: 300_00)
        cash_leg(e, amount_cents: -300_00)
      end

      expect(line(:unpaid_purchases).amount_cents).to eq(200_00)
      expect(line(:unpaid_purchases).hint_values).to eq(credits: 500_00, debits: 300_00)
      expect(bridge).to be_balanced
    end

    it "subtracts what customers and shipping companies still owe" do
      customer = ledger_treasury("customer_ar")
      courier  = ledger_treasury("shipping_company_ar")
      journal(description: "Sale on credit") do |e|
        party_leg(e, customer, type: "asset", debit: 100_00)
        party_leg(e, courier, type: "asset", debit: 40_00)
        post(e, code: 4001, name: "Sales", type: "revenue", credit: 140_00)
      end

      expect(line(:customers).amount_cents).to eq(-100_00)
      expect(line(:shipping_companies).amount_cents).to eq(-40_00)
      expect(bridge).to be_balanced
    end

    it "names sales recognised before their money arrived" do
      journal(description: "Daily sales") do |e|
        post(e, code: Accounting::SystemAccount::SALES_CLEARING.code, name: "Clearing", type: "asset", debit: 80_00)
        post(e, code: 4001, name: "Sales", type: "revenue", credit: 80_00)
      end

      expect(line(:sales_in_transit).amount_cents).to eq(-80_00)
      expect(bridge).to be_balanced
    end

    it "separates owner drawings, loans and assets, which never reach the P&L" do
      partner = Partner.create!(company: company, name: "Owner", ownership_percentage: 100)
      loan = Loan.create!(company: company, name: "Bank loan", loan_type: "bank_loan")
      { partner.account_code => ["equity", 400_00], loan.account_code => ["liability", 30_00], 1601 => ["asset", 20_00] }.each do |code, (type, cents)|
        journal(description: "Paid #{code}") do |e|
          post(e, code: code, name: type, type: type, debit: cents)
          cash_leg(e, amount_cents: -cents)
        end
      end

      expect(line(:financing).amount_cents).to eq(-400_00)
      expect(line(:loans).amount_cents).to eq(-30_00)
      expect(line(:investing).amount_cents).to eq(-20_00)
      expect(bridge).to be_balanced
    end

    it "names payroll earned in the period but not yet paid out" do
      staff = create(:user, company: company, role: "cashier", monthly_salary_cents: 300_000)
      journal(description: "Payroll earned") do |e|
        post(e, code: 5501, name: "Salaries", type: "expense", debit: 100_00)
        post(e, code: staff.account_code, name: staff.account_name, type: "liability", credit: 100_00)
      end
      journal(description: "Paid to staff") do |e|
        post(e, code: staff.account_code, name: staff.account_name, type: "liability", debit: 70_00)
        cash_leg(e, amount_cents: -70_00)
      end

      expect(line(:staff_balances).amount_cents).to eq(30_00)
      expect(line(:staff_balances).hint_values).to eq(credits: 100_00, debits: 70_00)
      expect(bridge).to be_balanced
    end

    it "names a drawer whose entry falls outside the period its shift is in" do
      session_id = SecureRandom.uuid
      TreasuryTransaction.create!(treasury: cash, user: owner, amount_cents: 60_00, kind: "drawer_reconcile",
                                  description: "Drawer", occurred_on: end_date, balance_after_cents: 0, company: company,
                                  source_record_type: "CashDrawerSession", source_record_id: session_id)
      journal(description: "Drawer", date: end_date + 1) do |e|
        e.update_columns(source_record_type: "CashDrawerSession", source_record_id: session_id)
        e.lines.create!(account_code: cash.account_code, account_name: cash.name, account_type: "asset", treasury: cash,
                        debit_cents: 60_00, credit_cents: 0)
      end

      expect(line(:drawer_timing).amount_cents).to eq(60_00)
      expect(bridge).to be_balanced
    end

    it "keeps correction entries on one line, out of the supplier and equity lines" do
      supplier = ledger_treasury("supplier_ap")
      entry = journal(description: "Correction") do |e|
        party_leg(e, supplier, type: "liability", debit: 90_00)
        post(e, code: 5100, name: "Purchases", type: "expense", credit: 25_00)
        post(e, code: Accounting::SystemAccount::EQUITY.code, name: "Equity", type: "equity", credit: 65_00)
      end
      AuditLogEntry.record!(action: Accounting::SaqrLedgerAlignment::AUDIT_ACTION, record: entry, user: owner, changes_snapshot: {})

      expect(bridge.lines.map { |l| [l.key, l.amount_cents] }).to eq([[:ledger_corrections, -25_00]])
      expect(bridge).to be_balanced
    end

    it "drops lines with nothing to say" do
      expect(bridge.lines).to be_empty
    end
  end

  describe "what the lines do not cover" do
    it "surfaces an account no line names" do
      journal(description: "Odd entry") do |e|
        post(e, code: 2900, name: "Some liability", type: "liability", credit: 90_00)
        cash_leg(e, amount_cents: 90_00)
      end

      expect(bridge.lines).to be_empty
      expect(bridge.residual_cents).to eq(90_00)
    end

    it "surfaces a treasury movement with no entry behind it" do
      treasury_txn(kind: "expense", amount_cents: -45_00)

      expect(bridge.residual_cents).to eq(-45_00)
    end
  end

  # ── The accrual split ───────────────────────────────────────────────
  #
  # An expense charged in one period and paid in another is exactly what the
  # voucher change introduced, and exactly what used to fall into the residual:
  # profit was down, cash had not moved, and no line named the difference.
  describe "expenses charged in one period and paid in another" do
    def line(key)
      bridge.lines.find { |l| l.key == key }
    end

    let(:category) do
      ExpenseCategory.create!(name: "Rent", category_type: "rent", position: 1, company: company)
    end

    # On account: no treasury, so nothing moved when it was recorded.
    def accrue_expense!(amount_cents:, date:)
      Expense.create!(expense_category: category, user: owner, company: company,
                      description: "Rent", amount_cents: amount_cents, expense_date: date)
    end

    it "names the charge in the period it was charged, and still closes" do
      accrue_expense!(amount_cents: 300_00, date: start_date + 2)

      expect(line(:unpaid_expenses).amount_cents).to eq(300_00)
      expect(bridge.residual_cents).to eq(0)
      expect(bridge).to be_balanced
    end

    it "names the payment in the period it was paid, and still closes" do
      expense = accrue_expense!(amount_cents: 300_00, date: start_date - 40)

      Accounting::RecordVoucherService.new(
        direction: Voucher::PAYMENT, treasury: cash, user: owner,
        amount_cents: 300_00, voucher_date: start_date + 3,
        allocations: [{ settles: expense, amount_cents: 300_00 }]
      ).call

      # Cash left this period against a charge made in an earlier one.
      expect(line(:unpaid_expenses).amount_cents).to eq(-300_00)
      expect(bridge.residual_cents).to eq(0)
    end

    it "nets to nothing when the expense is paid as it is recorded" do
      Expense.create!(expense_category: category, user: owner, company: company,
                      treasury: cash, description: "Rent paid now",
                      amount_cents: 300_00, expense_date: start_date + 2)

      expect(bridge.lines.map(&:key)).not_to include(:unpaid_expenses)
      expect(bridge.residual_cents).to eq(0)
    end
  end

  describe "income earned in one period and collected in another" do
    def line(key)
      bridge.lines.find { |l| l.key == key }
    end

    let(:income_category) do
      IncomeCategory.create!(name: "Catering", category_type: "catering",
                             position: 1, company: company)
    end

    it "names the uncollected revenue, and still closes" do
      Income.create!(income_category: income_category, user: owner, company: company,
                     description: "Catering", amount_cents: 400_00,
                     income_date: start_date + 1)

      expect(line(:uncollected_income).amount_cents).to eq(-400_00)
      expect(bridge.residual_cents).to eq(0)
    end

    it "names the collection of revenue recognised earlier, and still closes" do
      income = Income.create!(income_category: income_category, user: owner, company: company,
                              description: "Catering", amount_cents: 400_00,
                              income_date: start_date - 40)

      Accounting::RecordVoucherService.new(
        direction: Voucher::RECEIPT, treasury: cash, user: owner,
        amount_cents: 400_00, voucher_date: start_date + 5,
        allocations: [{ settles: income, amount_cents: 400_00 }]
      ).call

      expect(line(:uncollected_income).amount_cents).to eq(400_00)
      expect(bridge.residual_cents).to eq(0)
    end
  end
end
