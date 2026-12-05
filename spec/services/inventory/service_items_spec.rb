# frozen_string_literal: true

require "rails_helper"

# A service item (Ingredient#item_type "service"): billed on vendor invoices,
# never held in stock, booked to its own expense account instead of Purchases.
RSpec.describe "Service items" do
  let(:user) { create(:user) }
  let(:location) { create(:location, company: Current.company) }
  let(:supplier) { Supplier.create!(name: "Packing Co", lead_time_days: 1, company: Current.company) }
  let(:category) { IngredientCategory.create!(name: "Dry", position: 1, company: Current.company) }
  let(:delivery_account) do
    ExpenseCategory.create!(name: "Transport", category_type: "other", position: 1, company: Current.company)
  end
  let(:salt) do
    Ingredient.create!(name: "Salt", ingredient_category: category, unit: "kg", reorder_threshold: 0,
                       cost_per_unit_cents: 100, quantity_on_hand: 0, company: Current.company)
  end
  let(:delivery) do
    Ingredient.create!(name: "Delivery", ingredient_category: category, unit: "pieces", reorder_threshold: 5,
                       quantity_on_hand: 3, item_type: "service", expense_category: delivery_account,
                       company: Current.company)
  end

  def receive!(lines, number: "VI-SVC-1", discount: nil)
    invoice = VendorInvoice.new(supplier: supplier, user: user, location: location, invoice_number: number,
                                invoice_date: Date.current, received_on: Date.current, company: Current.company)
    invoice.assign_attributes(discount_type: "fixed_amount", discount_value: discount) if discount
    lines.each { |ingredient, qty, cents| invoice.vendor_invoice_lines.build(ingredient: ingredient, quantity: qty, line_total_cents: cents) }
    Inventory::ReceiveVendorInvoiceService.new(invoice, user).call
  end

  def entry_for(record)
    JournalEntry.where(source_record_type: record.class.name, source_record_id: record.id).sole
  end

  def debits(entry) = entry.lines.select { |l| l.debit_cents.positive? }.to_h { |l| [l.account_code, l.debit_cents] }
  def credits(entry) = entry.lines.select { |l| l.credit_cents.positive? }.to_h { |l| [l.account_code, l.credit_cents] }

  describe "Ingredient" do
    it "needs an expense account and starts with no stock levels" do
      expect(delivery.quantity_on_hand).to eq(0)
      expect(delivery.reorder_threshold).to eq(0)

      bare = Ingredient.new(name: "Tax", ingredient_category: category, unit: "pieces", item_type: "service",
                            company: Current.company)
      expect(bare).not_to be_valid
      expect(bare.errors[:expense_category_id]).to be_present
    end

    it "is never given stock" do
      adjustment = StockAdjustment.new(ingredient: delivery, user: user, location: location,
                                       quantity_delta: 1, adjustment_type: "manual_add")
      expect(adjustment).not_to be_valid
      expect(adjustment.errors[:ingredient]).to be_present
    end

    it "is never reported low or out of stock" do
      expect(delivery.stock_status).to eq(:ok)
      expect(delivery).not_to be_low_stock
    end
  end

  describe "receiving a vendor invoice" do
    it "stocks the goods only and books the service line to its expense account" do
      invoice = receive!([[salt, 10, 1_000], [delivery, 1, 250]])

      expect(salt.reload.quantity_on_hand).to eq(10)
      expect(delivery.reload.quantity_on_hand).to eq(0)
      expect(delivery.ingredient_locations).to be_empty
      expect(StockAdjustment.where(ingredient: delivery)).to be_empty
      expect(StockBatch.where(ingredient: delivery)).to be_empty
      expect(supplier.supplier_ingredients.where(ingredient: delivery)).to exist

      entry = entry_for(invoice)
      expect(debits(entry)).to eq(5100 => 1_000, delivery_account.account_code => 250)
      expect(entry.total_credits_cents).to eq(1_250)
    end

    it "shares an invoice discount across goods and services so the entry still balances" do
      invoice = receive!([[salt, 10, 1_000], [delivery, 1, 333]], discount: 100)

      entry = entry_for(invoice)
      expect(entry.total_debits_cents).to eq(invoice.total_cents)
      expect(entry.total_credits_cents).to eq(1_233)
      expect(debits(entry)[delivery_account.account_code]).to eq(308) # 1233 × 333 / 1333, rounded down; goods take the rest
    end

    it "books an invoice of services only entirely to the expense account" do
      invoice = receive!([[delivery, 1, 400]])
      expect(debits(entry_for(invoice))).to eq(delivery_account.account_code => 400)
    end
  end

  describe Inventory::ConvertToServiceItem do
    it "writes off the remaining balance, removes the branch rows and switches the type" do
      receive!([[salt, 2, 1_850]])
      expect(salt.reload.quantity_on_hand).to eq(2)

      described_class.call!(ingredient: salt, user: user, expense_category: delivery_account)

      salt.reload
      expect(salt).to be_service
      expect(salt.expense_category).to eq(delivery_account)
      expect(salt.quantity_on_hand).to eq(0)
      expect(salt.ingredient_locations).to be_empty
      expect(StockAdjustment.where(ingredient: salt, adjustment_type: "manual_remove").sum(:quantity_delta)).to eq(-2)
    end

    it "lets an invoice received before the switch be edited afterwards" do
      invoice = receive!([[salt, 2, 1_000]])
      described_class.call!(ingredient: salt, user: user, expense_category: delivery_account)
      line = invoice.vendor_invoice_lines.sole

      Inventory::UpdateVendorInvoiceService.new(
        invoice, user,
        { supplier_id: supplier.id, location_id: location.id, invoice_number: invoice.invoice_number,
          invoice_date: invoice.invoice_date, received_on: invoice.received_on,
          vendor_invoice_lines_attributes: { "0" => { id: line.id, ingredient_id: salt.id, quantity: "1", line_total_cents: 900 } } }
      ).call

      expect(salt.reload.quantity_on_hand).to eq(0)
      expect(debits(entry_for(invoice.reload))).to eq(delivery_account.account_code => 900)
    end

    it "is refused while a recipe still uses the item" do
      Recipe.create!(menu_item: create(:menu_item, company: Current.company), ingredient: salt, quantity_used: 1, unit: "kg")

      expect { described_class.call!(ingredient: salt, user: user, expense_category: delivery_account) }
        .to raise_error(described_class::Error)
      expect(salt.reload).to be_stocked
    end

    it "is refused by a plain update while stock is on hand" do
      receive!([[salt, 2, 1_000]])
      expect(salt.reload.update(item_type: "service", expense_category: delivery_account)).to be(false)
      expect(salt.errors[:item_type]).to be_present
    end
  end

  describe "vendor credit notes" do
    it "returns no stock for a service line and credits its expense account" do
      receive!([[salt, 10, 1_000], [delivery, 1, 250]])
      note = VendorCreditNote.create!(
        supplier: supplier, user: user, credit_note_date: Date.current, company: Current.company,
        kind: "goods_return", location: location,
        vendor_credit_note_lines_attributes: {
          "0" => { ingredient_id: salt.id, unit_id: salt.unit_ref&.id, quantity: "2", line_total_pounds: "2.00", position: "0" },
          "1" => { ingredient_id: delivery.id, unit_id: delivery.unit_ref&.id, quantity: "1", line_total_pounds: "2.50", position: "1" }
        }
      )

      Inventory::ConfirmVendorCreditNoteService.call!(credit_note: note, user: user)

      expect(salt.reload.quantity_on_hand).to eq(8)
      expect(StockAdjustment.where(ingredient: delivery)).to be_empty
      expect(credits(entry_for(note))).to eq(5100 => 200, delivery_account.account_code => 250)
    end

    it "voids a return made only of service lines" do
      note = VendorCreditNote.create!(
        supplier: supplier, user: user, credit_note_date: Date.current, company: Current.company,
        kind: "goods_return", location: location,
        vendor_credit_note_lines_attributes: {
          "0" => { ingredient_id: delivery.id, unit_id: delivery.unit_ref&.id, quantity: "1", line_total_pounds: "2.50", position: "0" }
        }
      )
      Inventory::ConfirmVendorCreditNoteService.call!(credit_note: note, user: user)

      Inventory::VoidVendorCreditNoteService.call!(credit_note: note, user: user)
      expect(note.reload).to be_void
    end
  end

  describe Inventory::ServiceCandidates do
    it "lists stock items bought one or two at a time and never drawn down" do
      transport = Ingredient.create!(name: "Transport", ingredient_category: category, unit: "pieces",
                                     reorder_threshold: 0, quantity_on_hand: 0, company: Current.company)
      receive!([[salt, 10, 1_000], [transport, 1, 500], [delivery, 1, 100]])

      rows = described_class.new.call
      expect(rows.map(&:ingredient)).to eq([transport])
      expect(rows.sole.billed_cents).to eq(500)
    end
  end
end
