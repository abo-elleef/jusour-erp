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

  def row(doc, name) = doc.css("tr[data-account]").find { |tr| tr.text.include?(name) }

  it "shows each treasury under its own code" do
    doc = page

    expect(row(doc, safe.name)["data-account"]).to eq("#{safe.account_code} #{safe.name}")
  end

  it "marks zero accounts for hiding and keeps drawers in their own section" do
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

  it "has every translation in both languages" do
    %w[ar en].each do |locale|
      doc = page(locale: locale)
      expect(doc.css(".translation_missing")).to be_empty
    end
  end
end
