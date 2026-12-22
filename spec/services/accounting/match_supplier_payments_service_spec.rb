# frozen_string_literal: true

require "rails_helper"

RSpec.describe Accounting::MatchSupplierPaymentsService do
  let(:company)  { Current.company }
  let(:user)     { create(:user, :owner, company: company) }
  let(:location) { create(:location, company: company) }
  let(:supplier) { Supplier.create!(name: "Fresh Farms", lead_time_days: 2, company: company) }
  let(:safe) do
    Treasury.create!(name: "Safe", treasury_type: "safe", balance_cents: 1_000_000,
                     opening_balance_cents: 1_000_000, company: company)
  end
  let(:ingredient) do
    create(:ingredient, company: company, name: "Kit", unit: "kg",
                        ingredient_category: create(:ingredient_category, company: company))
  end

  def receive!(cents, days_ago:, to: supplier)
    invoice = VendorInvoice.new(supplier: to, user: user, location: location, company: company,
                                invoice_date: Date.current - days_ago, received_on: Date.current - days_ago)
    invoice.vendor_invoice_lines.build(ingredient: ingredient, quantity: 1, line_total_cents: cents)
    Inventory::ReceiveVendorInvoiceService.new(invoice, user).call
  end

  def voucher!(cents, direction: Voucher::PAYMENT, **options)
    Accounting::RecordVoucherService.new(direction: direction, treasury: safe, user: user, amount_cents: cents,
                                         party_type: "Supplier", party_id: supplier.id, **options).call
  end

  def credit!(cents, invoice: nil)
    note = VendorCreditNote.create!(supplier: supplier, user: user, company: company, vendor_invoice: invoice,
                                    credit_note_date: Date.current, kind: "price_adjustment",
                                    vendor_credit_note_lines_attributes: [{ ingredient_id: ingredient.id, quantity: 1,
                                                                            line_total_cents: cents, position: 0 }])
    Inventory::ConfirmVendorCreditNoteService.call!(credit_note: note, user: user)
  end

  def due(*invoices) = invoices.map { |i| i.reload.balance_due_cents }
  def owed = supplier.reload.ap_balance_cents

  def edit!(invoice, cents, to: supplier)
    line = invoice.reload.vendor_invoice_lines.first
    Inventory::UpdateVendorInvoiceService.new(
      invoice, user, { supplier_id: to.id, vendor_invoice_lines_attributes: {
        "0" => { id: line.id, ingredient_id: ingredient.id, quantity: "1", line_total_cents: cents } } }
    ).call
  end

  it "closes the oldest invoice by invoice date, whatever order they were entered in" do
    newer = receive!(300, days_ago: 1)
    older = receive!(200, days_ago: 9)
    voucher!(250)

    expect(due(older, newer)).to eq([0, 250])
    expect(older).to be_paid
    expect(newer).to be_partially_paid
    expect(owed).to eq(250)
  end

  it "moves payments back to an older invoice entered late" do
    newer = receive!(300, days_ago: 1)
    voucher!(300)
    older = receive!(200, days_ago: 9)

    expect(due(older, newer)).to eq([0, 200])
  end

  it "holds money paid ahead for the next invoice" do
    voucher = voucher!(500)
    invoice = receive!(300, days_ago: 0)

    expect(invoice).to be_paid
    expect(voucher.reload.unallocated_cents).to eq(200)
  end

  it "moves no money itself" do
    voucher!(500)
    invoice = receive!(300, days_ago: 0)
    books = -> { [TreasuryTransaction.order(:id).pluck(:id, :amount_cents), JournalEntryLine.order(:id).pluck(:id, :debit_cents, :credit_cents), owed] }
    described_class.release!(invoice)

    expect { described_class.call(supplier) }.not_to(change { books.call })
    expect(invoice.reload).to be_paid
  end

  it "opens the invoices again when the voucher is voided, and another payment takes its place" do
    first = receive!(300, days_ago: 5)
    second = receive!(300, days_ago: 1)
    voided = voucher!(300)
    voucher!(300)
    voided.void_by_hand!(user: user)

    expect(due(first, second)).to eq([0, 300])
    expect(owed).to eq(300)
  end

  it "matches a credit note tied to no invoice, leaves the invoice editable, and undoes it on void" do
    invoice = receive!(300, days_ago: 1)
    note = credit!(100)

    expect(due(invoice)).to eq([200])
    expect(invoice).to be_editable
    Inventory::VoidVendorCreditNoteService.call!(credit_note: note, user: user)
    expect(due(invoice)).to eq([300])
  end

  it "makes room for a return on an invoice already paid, moving the payment on" do
    paid = receive!(300, days_ago: 5)
    voucher!(300)
    open = receive!(300, days_ago: 1)
    credit!(100, invoice: paid)

    expect(due(paid, open)).to eq([0, 200])
    expect(paid.credit_applied_cents).to eq(100)
    expect(owed).to eq(200)
  end

  it "passes a voided invoice's payment to the next one and keeps the voucher" do
    first = receive!(300, days_ago: 5)
    second = receive!(300, days_ago: 1)
    voucher = voucher!(300)
    Accounting::UndoVendorInvoiceService.new(invoice: first.reload, user: user).call

    expect(due(second)).to eq([0])
    expect(voucher.reload).not_to be_voided
    expect(safe.reload.balance_cents).to eq(999_700)
    expect(owed).to eq(0)
  end

  it "moves the excess on when a paid invoice is edited down" do
    first = receive!(300, days_ago: 5)
    second = receive!(300, days_ago: 1)
    voucher!(300)
    edit!(first, 200)

    expect(due(first, second)).to eq([0, 200])
  end

  it "leaves the payment with the supplier who got it when the invoice changes supplier" do
    other = Supplier.create!(name: "Other", lead_time_days: 1, company: company)
    invoice = receive!(300, days_ago: 5)
    voucher = voucher!(300)
    edit!(invoice, 300, to: other)

    expect(due(invoice)).to eq([300])
    expect(voucher.reload.unallocated_cents).to eq(300)
    expect([owed, other.reload.ap_balance_cents]).to eq([-300, 300])
  end

  it "never closes more than the balance says is settled, after a refund" do
    voucher!(300)
    voucher!(100, direction: Voucher::RECEIPT)
    invoice = receive!(300, days_ago: 0)

    expect(due(invoice)).to eq([100])
    expect(owed).to eq(100)
  end

  it "matches a journal entry on the supplier's payable" do
    invoice = receive!(300, days_ago: 1)
    post_journal_entry(300)

    expect(due(invoice)).to eq([0])
  end

  def post_journal_entry(cents)
    entry = JournalEntry.new(company: company, date: Date.current, description: "Settle", entry_type: "manual",
                             created_by: user, entry_number: JournalEntry.next_entry_number(company.id))
    payable = supplier.reload.ap_treasury
    [[payable, cents, 0], [safe, 0, cents]].each do |treasury, debit, credit|
      account = treasury.to_account
      entry.lines.build(treasury_id: treasury.id, account_code: account.code, account_name: account.name,
                        account_type: account.account_type, debit_cents: debit, credit_cents: credit)
    end
    entry.save!
    Admin::Accounting::BaseController.new.send(:sync_je_treasuries!, entry)
  end
end
