# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Branch on expenses, incomes and journal entries", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company)  { Current.company }
  let(:owner)    { create(:user, :owner, company: company) }
  let!(:cash) do
    Treasury.create!(name: "Cash", treasury_type: "cash_drawer", balance_cents: 100_000,
                     opening_balance_cents: 100_000, company: company)
  end
  let!(:rent)    { ExpenseCategory.create!(name: "Rent", category_type: "rent", company: company) }
  let!(:maadi)   { create(:location, name: "Maadi") }
  let!(:zamalek) { create(:location, name: "Zamalek") }

  before { sign_in owner }

  def expense!(amount_cents, location: nil, description: "Rent")
    Expense.create!(expense_category: rent, user: owner, company: company, treasury: cash,
                    description: description, amount_cents: amount_cents,
                    expense_date: Date.current, location: location)
  end

  it "offers the branch on the expense form and saves it" do
    get new_admin_accounting_expense_path
    expect(response.body).to include("Maadi", I18n.t("accounting.shared.whole_company"))

    post admin_accounting_expenses_path, params: {
      expense: { expense_category_id: rent.id, treasury_id: cash.id, description: "Maadi rent",
                 amount_pounds: "50", expense_date: Date.current.to_s, recurrence: "one_time",
                 location_id: maadi.id }
    }

    expense = Expense.find_by!(description: "Maadi rent")
    expect(expense.location).to eq(maadi)
    expect(JournalEntry.for_source(expense).first.location).to eq(maadi)
  end

  it "re-renders the form when the category needs a branch and none was picked" do
    rent.update!(requires_location: true)

    post admin_accounting_expenses_path, params: {
      expense: { expense_category_id: rent.id, treasury_id: cash.id, description: "No branch",
                 amount_pounds: "50", expense_date: Date.current.to_s, recurrence: "one_time" }
    }

    expect(response).to have_http_status(:unprocessable_entity)
    expect(response.body).to include(I18n.t("activerecord.errors.messages.required_by_category"))
    expect(Expense.where(description: "No branch")).to be_empty
  end

  it "filters the expense list by branch and by whole company" do
    expense!(1_000, location: maadi, description: "Maadi rent")
    expense!(2_000, description: "Head office rent")

    get admin_accounting_expenses_path(location_id: maadi.id)
    expect(response.body).to include("Maadi rent")
    expect(response.body).not_to include("Head office rent")

    get admin_accounting_expenses_path(location_id: JournalEntry::COMPANY_WIDE)
    expect(response.body).to include("Head office rent")
    expect(response.body).not_to include("Maadi rent")
  end

  it "saves a branch on a manual journal entry" do
    post admin_accounting_journal_entries_path, params: {
      journal_entry: {
        date: Date.current.to_s, description: "Branch accrual", location_id: zamalek.id,
        lines_attributes: {
          "0" => { account_encoded: "expense_category|#{rent.id}|Rent|expense", debit_pounds: "10", credit_pounds: "0" },
          "1" => { account_encoded: "treasury|#{cash.id}|Cash|asset", debit_pounds: "0", credit_pounds: "10" }
        }
      }
    }

    expect(JournalEntry.find_by!(description: "Branch accrual").location).to eq(zamalek)
  end

  it "shows the P&L by branch with a column per branch adding up to the total" do
    expense!(1_000, location: maadi)
    expense!(2_000, location: zamalek)
    expense!(4_000)

    get profit_loss_by_branch_admin_accounting_financial_statements_path(
      start_date: Date.current.beginning_of_month, end_date: Date.current.end_of_month
    )

    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Maadi", "Zamalek", I18n.t("accounting.shared.whole_company"),
                                      I18n.t("accounting.branch_profit_loss.title"))
    report = controller.instance_variable_get(:@report)
    expect(report.total_column.operating_expenses_cents).to eq(7_000)
  end

  it "narrows the general ledger to a branch" do
    expense!(1_000, location: maadi)
    expense!(2_000)
    account = Accounting::TrialBalanceService.accounts.find { |a| a.code == rent.account_code }

    get general_ledger_admin_accounting_ledger_reports_path(
      account: account.key, location_id: maadi.id,
      start_date: Date.current.beginning_of_month, end_date: Date.current.end_of_month
    )

    expect(controller.instance_variable_get(:@ledger).debit_cents).to eq(1_000)
  end
end
