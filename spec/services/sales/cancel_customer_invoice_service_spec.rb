# frozen_string_literal: true

require "rails_helper"

RSpec.describe Sales::CancelCustomerInvoiceService do
  include ActiveJob::TestHelper

  let(:company) { create(:company) }
  let(:user) { create(:user, company: company) }
  let(:location) { create(:location, company: company) }
  let(:category) { create(:ingredient_category, company: company) }
  let(:ingredient) { create(:ingredient, company: company, ingredient_category: category, name: "Implant Kit", unit: "kg") }
  let(:customer) { create(:customer, company: company, name: "Bazzar Clinic", customer_type: "commercial") }

  before do
    Current.company = company
    StockBatch.create!(ingredient: ingredient, location: location, quantity_received: 100,
      quantity_remaining: 100, cost_per_unit_cents: 1_000, received_on: Date.current)
    IngredientLocation.create!(ingredient: ingredient, location: location, quantity_on_hand: 100)
  end

  def on_hand = IngredientLocation.find_by(ingredient: ingredient, location: location)&.quantity_on_hand.to_d
  def batches_left = ingredient.stock_batches.where(location: location).sum(:quantity_remaining).to_d

  def confirmed_invoice(qty: 5, price_cents: 20_000, **attrs)
    inv = CustomerInvoice.new(company: company, customer: customer, user: user,
      location: location, invoice_date: Date.current, **attrs)
    inv.customer_invoice_lines.build(ingredient: ingredient, quantity: qty,
      unit: ingredient.unit, unit_price_cents: price_cents)
    inv.save!
    Sales::ConfirmCustomerInvoiceService.new(inv, user).call
    inv.reload
  end

  def cancel(inv, reason: "Customer changed the order")
    described_class.new(inv, user, reason: reason).call
  end

  it "paid from customer credit: gives the credit back and returns the stock" do
    Accounting::CustomerArLedgerService.new(customer).credit!(amount_cents: 150_000, user: user, occurred_on: Date.current)
    inv = confirmed_invoice(payment_method: "customer_credit")
    expect(inv.status).to eq("confirmed")
    expect(customer.reload.ar_balance_cents).to eq(-50_000)

    cancel(inv)

    expect(inv.reload.status).to eq("void")
    expect(customer.reload.ar_balance_cents).to eq(-150_000)
    expect(customer.total_spent_cents).to eq(0)
    expect(TreasuryTransaction.where(source_record: inv)).to be_empty
    expect(JournalEntry.unscoped.where(source_record: inv)).to be_empty
    expect(on_hand).to eq(100)
  end

  it "on account: returns the stock at its cost, clears the receivable and its journal entry" do
    inv = confirmed_invoice
    on_hand_after_sale = on_hand
    expect(customer.reload.ar_balance_cents).to eq(100_000)
    expect(JournalEntry.unscoped.where(source_record: inv)).to exist

    cancel(inv)

    inv.reload
    expect(inv.status).to eq("void")
    expect(inv.voided_by).to eq(user)
    expect(inv.voided_at).to be_present
    expect(inv.void_reason).to eq("Customer changed the order")

    expect(customer.reload.ar_balance_cents).to eq(0)
    expect(customer.total_spent_cents).to eq(0)
    expect(TreasuryTransaction.where(source_record: inv)).to be_empty
    expect(JournalEntry.unscoped.where(source_record: inv)).to be_empty

    expect(on_hand_after_sale).to eq(95)
    expect(on_hand).to eq(100)
    expect(batches_left).to eq(100)
    back = StockAdjustment.find_by(source: inv, adjustment_type: "customer_return")
    expect(back.quantity_delta.to_d).to eq(5)
    expect(back.unit_cost_cents).to eq(StockAdjustment.find_by(source: inv, adjustment_type: "customer_sale").unit_cost_cents)
  end

  it "cash: takes the money back out of the treasury it went into" do
    treasury = Treasury.create!(name: "Drawer", treasury_type: "cash_drawer", balance_cents: 5_000,
      opening_balance_cents: 0, company: company)
    user.update!(assigned_treasury: treasury)
    inv = confirmed_invoice(payment_method: "cash")
    expect(treasury.reload.balance_cents).to eq(105_000)

    cancel(inv)

    expect(treasury.reload.balance_cents).to eq(5_000)
    expect(TreasuryTransaction.where(source_record: inv)).to be_empty
    expect(JournalEntry.unscoped.where(source_record: inv)).to be_empty
    expect(customer.reload.total_spent_cents).to eq(0)
    expect(batches_left).to eq(100)
  end

  it "cash on delivery, not shipped yet: only stock comes back, and it leaves the shipping queue" do
    shipping_company = create(:shipping_company, company: company)
    inv = confirmed_invoice(payment_method: "cash_on_delivery", fulfillment_method: "delivery",
      shipping_company: shipping_company)
    expect(inv.shipping_status).to eq("waiting_for_shipping")

    cancel(inv)

    inv.reload
    expect(inv.status).to eq("void")
    expect(inv.shipping_status).to be_nil
    expect(batches_left).to eq(100)
    expect(customer.reload.total_spent_cents).to eq(0)
  end

  it "needs a reason" do
    inv = confirmed_invoice

    expect { cancel(inv, reason: "  ") }.to raise_error(described_class::Error)
    expect(inv.reload.status).to eq("confirmed")
  end

  it "refuses once the shipping company has it" do
    shipping_company = create(:shipping_company, company: company)
    inv = confirmed_invoice(payment_method: "cash_on_delivery", fulfillment_method: "delivery",
      shipping_company: shipping_company)
    Sales::DispatchCustomerInvoiceService.new(inv, user).call

    expect { cancel(inv.reload) }.to raise_error(described_class::Error, I18n.t("sales.customer_invoices.errors.cancel_dispatched"))
    expect(inv.reload.status).to eq("confirmed")
  end

  it "refuses while a credit note points at it, and changes nothing" do
    inv = confirmed_invoice
    note = CreditNote.new(company: company, customer: customer, user: user, location: location,
      credit_note_date: Date.current, customer_invoice: inv)
    note.credit_note_lines.build(ingredient: ingredient, quantity: 1, unit: ingredient.unit, unit_price_cents: 1_000)
    note.save!

    expect { cancel(inv) }.to raise_error(described_class::Error, I18n.t("sales.customer_invoices.errors.cancel_has_credit_notes"))
    expect(inv.reload.status).to eq("confirmed")
    expect(customer.reload.ar_balance_cents).to eq(100_000)

    note.update!(status: "void")
    cancel(inv)
    expect(inv.reload.status).to eq("void")
  end

  it "refuses a draft (that one is voided without a cancel)" do
    inv = CustomerInvoice.new(company: company, customer: customer, user: user,
      location: location, invoice_date: Date.current)
    inv.customer_invoice_lines.build(ingredient: ingredient, quantity: 1, unit: ingredient.unit, unit_price_cents: 1_000)
    inv.save!

    expect { cancel(inv) }.to raise_error(described_class::Error)
  end
end
