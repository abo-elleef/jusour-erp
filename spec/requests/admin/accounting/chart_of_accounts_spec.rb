# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Chart of accounts", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { Current.company }
  let(:owner) { create(:user, :owner, company: company) }
  let!(:safe) { treasury("Main safe", "safe", 50_000) }
  let!(:wallet) { treasury("Empty wallet", "mobile_wallet", 0) }
  let!(:drawers) { [treasury("Drawer Ali", "cash_drawer", 0), treasury("Drawer Omar", "cash_drawer", 0)] }

  before { sign_in owner }

  def treasury(name, type, cents)
    Treasury.create!(name: name, treasury_type: type, company: company, balance_cents: cents, opening_balance_cents: cents)
  end

  def page(**params)
    get admin_accounting_chart_of_accounts_path(params)
    expect(response).to have_http_status(:ok)
    Nokogiri::HTML(response.body)
  end

  # Debits the safe and credits another account.
  def post!(date, cents, account)
    code, name, type = account
    JournalEntry.create!(
      company: company, created_by: owner, date: date, description: "Entry",
      entry_number: JournalEntry.next_entry_number(company.id),
      lines_attributes: [
        { account_code: safe.account_code, account_name: safe.name, account_type: "asset", treasury_id: safe.id,
          debit_cents: cents, credit_cents: 0 },
        { account_code: code, account_name: name, account_type: type, debit_cents: 0, credit_cents: cents }
      ]
    )
  end

  def row(doc, name) = doc.css("tr[data-account]").find { |tr| tr.text.include?(name) }

  it "shows each treasury under its own code" do
    doc = page

    expect(row(doc, safe.name)["data-account"]).to eq("#{safe.account_code} #{safe.name}")
  end

  it "marks zero accounts for hiding and keeps drawers in their own section" do
    post!(Date.current, 50_000, [3000, "Capital", "equity"])
    doc = page

    expect(row(doc, wallet.name)["data-zero"]).to eq("true")
    expect(row(doc, safe.name)["data-zero"]).to be_nil
    section = doc.at_css("[data-testid='coa-group-drawers']")
    expect(section["data-zero"]).to eq("true")
    expect(section.css("tr[data-account]").map(&:text)).to include(*drawers.map { |drawer| a_string_including(drawer.name) })
    expect(doc.at_css(".account-table")["class"]).not_to include("show-zero")
    expect(page(show_zero: 1).at_css(".account-table")["class"]).to include("show-zero")
  end

  it "links an account to its general ledger once it has journal lines" do
    entry = JournalEntry.create!(company: company, created_by: owner, date: Date.current, description: "Opening",
                                 entry_number: JournalEntry.next_entry_number(company.id), entry_type: "auto")
    entry.lines.create!(account_code: safe.account_code, account_name: safe.name, account_type: "asset",
                        treasury_id: safe.id, debit_cents: 50_000, credit_cents: 0)
    entry.lines.create!(account_code: 3000, account_name: "Capital", account_type: "equity", debit_cents: 0, credit_cents: 50_000)

    doc = page
    expect(row(doc, wallet.name).at_css("a")).to be_nil
    get row(doc, safe.name).at_css("a")["href"]

    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Opening")
  end

  it "shows balances as the entries stood on the end date, with capital and profit on their own" do
    post!(Date.new(2026, 7, 15), 100_000, [3000, "Capital", "equity"])
    post!(Date.new(2026, 11, 5), 30_000, [4001, "Sales", "revenue"])
    post!(Date.new(2026, 12, 5), 7_000, [4001, "Sales", "revenue"])

    doc = page(start_date: "2026-11-01", end_date: "2026-11-30")

    expect(row(doc, safe.name).text).to include("1,300.00")
    expect(row(doc, "3000").text).to include("1,000.00")
    expect(row(doc, I18n.t("accounting.financial_statements.current_year_profit")).text).to include("300.00")
  end

  it "lists what customers owe" do
    customer = create(:customer, company: company, name: "Nile Clinic", customer_type: "commercial")
    receivable = customer.ar_treasury || treasury("Nile Clinic", "customer_ar", 0)

    expect(row(page, receivable.name)["data-account"]).to start_with(receivable.account_code.to_s)
  end

  it "has every translation in both languages" do
    %w[ar en].each do |locale|
      doc = page(locale: locale)
      expect(doc.css(".translation_missing")).to be_empty
    end
  end
end
