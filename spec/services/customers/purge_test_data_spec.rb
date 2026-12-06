# frozen_string_literal: true

require "rails_helper"

RSpec.describe Customers::PurgeTestData do
  let(:company) { create(:company, business_type: "distribution") }
  let(:user) { create(:user, :owner, company: company) }
  let(:location) { create(:location, company: company) }
  let(:category) { create(:ingredient_category, company: company) }
  let!(:ingredient) do
    create(:ingredient, company: company, ingredient_category: category, name: "Composite", unit: "pieces")
  end
  let(:drawer) { user.assigned_treasury }
  let(:lead) { create(:lead, company: company, created_by: user) }
  let(:customer) do
    create(:customer, company: company, name: "Test Doctor", customer_type: "regular", originating_lead: lead)
  end
  let(:real_customer) { create(:customer, company: company, name: "Real Doctor", customer_type: "regular") }

  before do
    Current.company = company
    StockBatch.create!(ingredient: ingredient, location: location, quantity_received: 10,
      quantity_remaining: 10, cost_per_unit_cents: 1_000, received_on: Date.current)
    IngredientLocation.create!(ingredient: ingredient, location: location, quantity_on_hand: 10)
  end

  def sell!(to:, qty: 2, cents: 50_000)
    invoice = CustomerInvoice.new(company: company, customer: to, user: user,
      location: location, invoice_date: Date.current, payment_method: "cash")
    invoice.customer_invoice_lines.build(ingredient: ingredient, quantity: qty,
      unit: ingredient.unit, unit_price_cents: cents)
    invoice.save!
    Sales::ConfirmCustomerInvoiceService.new(invoice, user).call
    invoice.reload
  end

  def on_hand = IngredientLocation.find_by(ingredient: ingredient, location: location).quantity_on_hand.to_d
  def in_batches = StockBatch.where(ingredient: ingredient, location: location).sum(:quantity_remaining).to_d

  let!(:test_invoice) { sell!(to: customer, qty: 2) }
  let!(:ticket) { Ticket.create!(customer: customer, customer_invoice: test_invoice, opened_by: user, subject: "Test") }
  let!(:real_invoice) { sell!(to: real_customer, qty: 3, cents: 10_000) }

  before do
    CustomerActivity.create!(customer: customer, user: user, activity_type: "call", note: "hi")
    LeadActivity.create!(lead: lead, user: user, activity_type: "note", note: "x")
  end

  it "unwinds money and stock and removes everything about the customer" do
    expect(drawer.reload.balance_cents).to eq(130_000)
    expect(on_hand).to eq(5)

    result = described_class.new(customer, apply: true).call

    expect(result.applied).to be(true)
    expect(drawer.reload.balance_cents).to eq(30_000)
    expect(on_hand).to eq(7)
    expect(in_batches).to eq(7)
    expect(ingredient.reload.quantity_on_hand.to_d).to eq(7)

    # The later sale's running balances follow the undone rows.
    expect(TreasuryTransaction.find_by(source_record: real_invoice).balance_after_cents).to eq(30_000)
    expect(StockAdjustment.find_by(source: real_invoice).balance_after.to_d).to eq(7)

    expect(Customer.exists?(customer.id)).to be(false)
    expect(CustomerInvoice.exists?(test_invoice.id)).to be(false)
    expect(JournalEntry.where(source_record: test_invoice)).to be_empty
    expect(StockAdjustment.where(source: test_invoice)).to be_empty
    expect(Ticket.exists?(ticket.id)).to be(false)
    expect(Lead.exists?(lead.id)).to be(false)
    expect(LeadActivity.where(lead_id: lead.id)).to be_empty
    expect(CustomerActivity.where(customer_id: customer.id)).to be_empty

    # The real customer is untouched.
    expect(CustomerInvoice.exists?(real_invoice.id)).to be(true)
    expect(JournalEntry.where(source_record: real_invoice)).to exist
    revenue = JournalEntryLine.joins(:journal_entry).where(journal_entries: { company_id: company.id })
    expect(revenue.sum(:debit_cents)).to eq(revenue.sum(:credit_cents))
  end

  it "changes nothing on a dry run but reports what it would do" do
    result = described_class.new(customer, apply: false).call

    expect(result.log.join("\n")).to include(test_invoice.invoice_number, "delete customer Test Doctor")
    expect(Customer.exists?(customer.id)).to be(true)
    expect(drawer.reload.balance_cents).to eq(130_000)
    expect(on_hand).to eq(5)
    expect(JournalEntry.where(source_record: test_invoice)).to exist
  end

  it "keeps the lead when asked" do
    described_class.new(customer, apply: true, keep_lead: true).call

    expect(lead.reload.customer_id).to be_nil
    expect(LeadActivity.where(lead_id: lead.id)).to exist
  end

  it "refuses a customer named on a voucher" do
    allow(Voucher).to receive(:unscoped).and_return(double(where: double(count: 1)))

    expect { described_class.new(customer, apply: true).call }.to raise_error(described_class::Refused, /voucher/)
    expect(Customer.exists?(customer.id)).to be(true)
  end
end
