# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Admin customers index balance filter", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { create(:company, feature_overrides: { "ar_credit_sales" => true }) }
  let(:owner) { create(:user, :owner, company: company) }

  before do
    Current.company = company
    sign_in owner
    customer_with_balance("Small Debtor", "01011111111", 10_000)
    customer_with_balance("Big Debtor", "01022222222", 75_000)
    customer_with_balance("Creditor", "01033333333", -20_000)
    customer_with_balance("Settled", "01044444444", 0)
    create(:customer, company: company, name: "No Ledger", email: nil, phone: "01055555555")
  end

  def customer_with_balance(name, phone, cents)
    customer = create(:customer, company: company, name: name, email: nil, phone: phone)
    Accounting::CustomerArLedgerService.new(customer).ensure_treasury!
    customer.reload.ar_treasury.update_columns(balance_cents: cents)
  end

  def listed
    names = ["Small Debtor", "Big Debtor", "Creditor", "Settled", "No Ledger"]
    names.select { |name| response.body.include?(name) }
  end

  it "lists only customers who owe us" do
    get admin_customers_path, params: { balance: "debit" }

    expect(listed).to contain_exactly("Small Debtor", "Big Debtor")
    expect(response.body).to include("750.00")
  end

  it "lists only customers we owe" do
    get admin_customers_path, params: { balance: "credit" }

    expect(listed).to contain_exactly("Creditor")
    expect(response.body).to include("200.00")
  end

  it "lists everyone without the filter or with an unknown value" do
    [{}, { balance: "bogus" }, { sort: "balance_due_cents" }].each do |params|
      get admin_customers_path, params: params
      expect(response).to have_http_status(:ok)
      expect(listed.size).to eq(5)
    end
  end

  it "sorts by balance and combines with the search" do
    get admin_customers_path, params: { balance: "debit", sort: "balance_due_cents", dir: "desc" }
    expect(response.body.index("Big Debtor")).to be < response.body.index("Small Debtor")

    get admin_customers_path, params: {
      balance: "debit", q: { name_or_email_or_phone_or_phone_secondary_or_legacy_code_cont: "Small" }
    }
    expect(listed).to eq(["Small Debtor"])
  end

  it "narrows the CSV export too" do
    get admin_customers_path(format: :csv), params: { balance: "credit" }

    expect(listed).to eq(["Creditor"])
  end

  it "is not offered when the company does not sell on credit" do
    company.update!(feature_overrides: { "ar_credit_sales" => false })

    get admin_customers_path, params: { balance: "debit" }

    expect(listed.size).to eq(5)
    expect(response.body).not_to include('name="balance"')
  end
end
