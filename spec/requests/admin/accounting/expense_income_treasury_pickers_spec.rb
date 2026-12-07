# frozen_string_literal: true

require "rails_helper"

# The treasury pickers on the expense and income pages (form and index filter)
# are searchable, and never offer a customer AR or supplier AP ledger: money
# for an expense or income moves through a real treasury, never a ledger.
RSpec.describe "Expense and income treasury pickers", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { Current.company }
  let(:owner)   { create(:user, :owner, company: company) }

  let!(:cash) do
    Treasury.create!(name: "Main Safe", treasury_type: "safe", company: company)
  end
  let!(:vendor_ap) do
    Treasury.create!(name: "Vendor AP Ledger", treasury_type: "supplier_ap", company: company)
  end
  let!(:customer_ar) do
    Treasury.create!(name: "Customer AR Ledger", treasury_type: "customer_ar", company: company)
  end

  before do
    ExpenseCategory.create!(name: "Supplies", category_type: "other", position: 1, company: company)
    IncomeCategory.create!(name: "Other income", category_type: "other", position: 1, company: company)
    sign_in owner
  end

  # The options the searchable select reads, from the element that carries them
  # nearest to the treasury_id field.
  def treasury_options(body)
    page = Nokogiri::HTML(body)
    hidden = page.at_css("input[type=hidden][name$='[treasury_id]'], input[type=hidden][name='treasury_id']")
    expect(hidden).to be_present, "no searchable treasury_id field on the page"
    holder = hidden.ancestors.find { |node| node["data-searchable-select-options"] }
    JSON.parse(holder["data-searchable-select-options"]).map { |option| option["label"] }
  end

  {
    "new expense"    => -> { new_admin_accounting_expense_path },
    "new income"     => -> { new_admin_accounting_income_path },
    "expenses index" => -> { admin_accounting_expenses_path },
    "incomes index"  => -> { admin_accounting_incomes_path }
  }.each do |page_name, path|
    it "offers a searchable treasury list without AR/AP ledgers on the #{page_name} page" do
      get instance_exec(&path)

      expect(response).to have_http_status(:ok)
      body = Nokogiri::HTML(response.body)
      expect(body.at_css("select[name$='[treasury_id]'], select[name='treasury_id']")).to be_nil

      labels = treasury_options(response.body)
      expect(labels).to include("Main Safe")
      expect(labels).not_to include("Vendor AP Ledger", "Customer AR Ledger")
    end
  end

  it "keeps 'on account' pickable on the expense form" do
    get new_admin_accounting_expense_path

    expect(treasury_options(response.body).first).to eq(I18n.t("accounting.expenses.on_account_option"))
  end

  it "still saves an expense against the picked treasury" do
    category = ExpenseCategory.first
    expect {
      post admin_accounting_expenses_path, params: {
        expense: { expense_category_id: category.id, treasury_id: cash.id, amount_pounds: "50",
                   expense_date: Date.current, description: "Pens", recurrence: "one_time" }
      }
    }.to change(Expense, :count).by(1)
    expect(Expense.last.treasury).to eq(cash)
  end
end
