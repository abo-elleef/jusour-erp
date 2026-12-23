# frozen_string_literal: true

require "rails_helper"

# Every statement of account names its two money columns Debit and Credit, with
# Debit first in the markup. The page direction does the rest: Debit is on the
# left in English and on the right in Arabic.
RSpec.describe "Debit and credit columns on statements of account", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { create(:company, business_type: "distribution") }
  let(:owner) { create(:user, :owner, company: company) }
  let(:cash) do
    Treasury.create!(company: company, name: "Cash", treasury_type: "safe",
                     opening_balance_cents: 1_000_000, balance_cents: 1_000_000)
  end
  let(:range) { { start_date: Date.current - 30, end_date: Date.current } }

  before do
    Current.company = company
    sign_in owner
  end

  def add_movements(treasury, *amounts)
    balance = treasury.balance_cents
    amounts.each do |cents|
      balance += cents
      treasury.treasury_transactions.create!(company: company, user: owner, kind: "adjustment", amount_cents: cents,
                                             balance_after_cents: balance, occurred_on: Date.current - 1,
                                             description: "Move #{cents}")
    end
    treasury.update_columns(balance_cents: balance)
  end

  # Header => cell text for the row holding `text`. The statement is the last
  # table on the page (staff have pending payroll tables above it).
  def row_cells(text)
    page = Nokogiri::HTML(response.body)
    table = page.css("table").last
    headers = table.css("thead th").map { |th| th.text.strip }
    row = table.css("tbody tr").find { |tr| tr.text.include?(text) }
    headers.zip(row.css("td").map { |td| td.text.strip }).to_h
  end

  { en: %w[Debit Credit ltr], ar: %w[مدين دائن rtl] }.each do |locale, (debit, credit, direction)|
    context "in #{locale}" do
      before do
        patch locale_path(locale: locale)
        Current.company = company # the request resets it
      end

      def expect_debit_then_credit(text, debit, credit, direction)
        expect(response).to have_http_status(:ok)
        expect(Nokogiri::HTML(response.body).at_css("html")["dir"]).to eq(direction)
        headers = row_cells(text).keys
        expect(headers.index(credit)).to eq(headers.index(debit) + 1)
      end

      it "credits a supplier for what we owe and debits what settles it" do
        supplier = Supplier.create!(name: "Mill", lead_time_days: 1, company: company)
        add_movements(supplier.ap_treasury || supplier.ensure_ap_treasury!, 25_000, -5_000)

        get statement_admin_inventory_supplier_path(supplier, range)

        expect_debit_then_credit("Move 25000", debit, credit, direction)
        expect(row_cells("Move 25000")).to include(debit => "", credit => "250.00")
        expect(row_cells("Move -5000")).to include(debit => "50.00", credit => "")
      end

      it "debits a customer for what they owe and credits what settles it" do
        customer = create(:customer, company: company, customer_type: "commercial")
        ledger = Accounting::CustomerArLedgerService.new(customer)
        ledger.charge!(amount_cents: 25_000, user: owner, occurred_on: Date.current - 2, description: "Charge")
        ledger.settle!(treasury: cash, amount_cents: 5_000, user: owner, occurred_on: Date.current - 1,
                       description: "Receipt")

        get statement_admin_customer_path(customer, range)

        expect_debit_then_credit("Charge", debit, credit, direction)
        expect(row_cells("Charge")).to include(debit => "250.00", credit => "")
        expect(row_cells("Receipt")).to include(debit => "", credit => "50.00")
      end

      it "keeps the same two columns on the staff statement" do
        staff = create(:user, company: company, role: "cashier")
        Accounting::RecordVoucherService.new(direction: "payment", treasury: cash, user: owner, amount_cents: 5_000,
                                             voucher_date: Date.current - 1, party_type: "User", party_id: staff.id).call
        number = Voucher.where(company: company).sole.number

        get statement_admin_user_path(staff, range)

        expect_debit_then_credit(number, debit, credit, direction)
        expect(row_cells(number)).to include(debit => "50.00", credit => "")
      end
    end
  end
end
