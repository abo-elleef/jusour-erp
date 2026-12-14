# frozen_string_literal: true

require "rails_helper"

RSpec.describe Accounting::CustomerStatementService do
  let(:company) { create(:company, business_type: "distribution") }
  let(:owner) { create(:user, :owner, company: company) }
  let(:customer) { create(:customer, company: company, name: "Clinic", customer_type: "commercial") }
  let(:cash) do
    Treasury.create!(company: company, name: "Cash", treasury_type: "safe",
                     opening_balance_cents: 0, balance_cents: 0)
  end
  let(:ledger) { Accounting::CustomerArLedgerService.new(customer) }

  before { Current.company = company }

  def statement(from, to)
    described_class.new(customer.reload, start_date: from, end_date: to).call
  end

  it "is empty for a customer who never bought on credit" do
    result = statement(Date.new(2026, 1, 1), Date.new(2026, 12, 31))
    expect(result.rows).to be_empty
    expect(result.closing_balance_cents).to eq(0)
  end

  context "with movements" do
    before do
      # Recorded out of date order on purpose: the 3 June charge is entered last.
      ledger.charge!(amount_cents: 100_000, user: owner, occurred_on: Date.new(2026, 5, 10))
      ledger.settle!(treasury: cash, amount_cents: 40_000, user: owner, occurred_on: Date.new(2026, 6, 15))
      ledger.credit!(amount_cents: 10_000, user: owner, occurred_on: Date.new(2026, 7, 1))
      ledger.charge!(amount_cents: 5_000, user: owner, occurred_on: Date.new(2026, 6, 3))
    end

    it "runs the balance in date order and ties to the customer's AR balance" do
      result = statement(Date.new(2026, 1, 1), Date.new(2026, 12, 31))

      expect(result.rows.map(&:occurred_on)).to eq([Date.new(2026, 5, 10), Date.new(2026, 6, 3),
                                                    Date.new(2026, 6, 15), Date.new(2026, 7, 1)])
      expect(result.rows.map(&:balance_cents)).to eq([100_000, 105_000, 65_000, 55_000])
      expect(result.rows.map(&:kind)).to eq(%w[ar_invoice ar_invoice ar_payment ar_credit_note])
      expect(result.opening_balance_cents).to eq(0)
      expect(result.total_increase_cents).to eq(105_000)
      expect(result.total_decrease_cents).to eq(50_000)
      expect(result.closing_balance_cents).to eq(customer.reload.ar_balance_cents)
    end

    it "carries earlier movements into the opening balance when the range starts later" do
      result = statement(Date.new(2026, 6, 10), Date.new(2026, 6, 30))

      expect(result.opening_balance_cents).to eq(105_000)
      expect(result.rows.map(&:decrease_cents)).to eq([40_000])
      expect(result.closing_balance_cents).to eq(65_000)
    end
  end

  it "shows a row whose source class no longer exists, without a link" do
    ledger.charge!(amount_cents: 20_000, user: owner, occurred_on: Date.new(2026, 3, 1))
    customer.ar_treasury.treasury_transactions.update_all(source_record_type: "CustomerPayment",
                                                          source_record_id: SecureRandom.uuid)

    row = statement(Date.new(2026, 1, 1), Date.new(2026, 12, 31)).rows.sole
    expect(row.source).to be_nil
    expect(row.balance_cents).to eq(20_000)
  end
end
