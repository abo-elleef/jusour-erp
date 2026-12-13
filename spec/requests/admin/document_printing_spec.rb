# frozen_string_literal: true

require "rails_helper"

# Vouchers, customer invoices and credit notes print from the browser in two
# sizes: an 80mm thermal roll (the order receipt's print_receipt layout) and A4.
RSpec.describe "Printing documents in 80mm and A4", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { create(:company, business_type: "distribution", name: "Bazzar Dent") }
  let(:owner) { create(:user, :owner, company: company, name: "Omar Owner") }
  let(:location) { create(:location, company: company, name: "Main Branch") }
  let(:category) { create(:ingredient_category, company: company) }
  let(:ingredient) { create(:ingredient, company: company, ingredient_category: category, name: "Composite Kit", unit: "kg") }
  let(:customer) { create(:customer, company: company, name: "Dr Clinic", phone: "01000000001", customer_type: "commercial") }
  let(:cash) do
    Treasury.create!(name: "Main Cash", treasury_type: "cash_drawer", balance_cents: 500_000,
                     opening_balance_cents: 500_000, company: company)
  end

  before do
    Current.company = company
    sign_in owner
  end

  def page_for(response) = Nokogiri::HTML(response.body)

  def invoice(status: "draft")
    inv = CustomerInvoice.new(company: company, customer: customer, user: owner, location: location,
                              invoice_date: Date.new(2026, 12, 1), notes: "Deliver before noon")
    inv.customer_invoice_lines.build(ingredient: ingredient, quantity: 3, unit: ingredient.unit, unit_price_cents: 12_500)
    inv.save!
    inv.update_columns(status: status) unless status == "draft"
    inv
  end

  def credit_note
    cn = CreditNote.new(company: company, customer: customer, user: owner, location: location,
                        customer_invoice: invoice(status: "confirmed"),
                        credit_note_date: Date.new(2026, 12, 2), restock: false)
    cn.credit_note_lines.build(ingredient: ingredient, quantity: 1, unit: ingredient.unit, unit_price_cents: 12_500)
    cn.save!
    cn
  end

  def voucher(settles: nil)
    v = Voucher.create!(company: company, direction: Voucher::RECEIPT, treasury: cash, user: owner,
                        amount_cents: 37_500, voucher_date: Date.new(2026, 12, 3), party: customer,
                        notes: "Cheque 4411")
    PaymentAllocation.create!(company: company, payment: v, settles: settles, amount_cents: 37_500) if settles
    v
  end

  def expect_size(response, size)
    expect(response).to have_http_status(:ok)
    css = size == "80mm" ? "size: 80mm 100mm; margin: 0" : "size: A4"
    expect(response.body).to include(css)
    expect(page_for(response).at_css("[data-controller='auto-print']")).to be_present
    # 80mm: the page height is measured to the content, so the roll stops with the text.
    expect(page_for(response).at_css("body[data-controller='receipt-length']").present?).to eq(size == "80mm")
  end

  describe "vouchers" do
    it "prints a receipt voucher on an 80mm roll, without the party's balance" do
      v = voucher(settles: invoice(status: "confirmed"))

      get print_admin_accounting_voucher_path(v, size: "80mm", locale: "en")

      expect_size(response, "80mm")
      page = page_for(response)
      expect(page.at_css("title").text).to eq(v.number)
      expect(page.at_css("[data-testid='print-letterhead']").text).to include("Bazzar Dent", v.number, "Receipt voucher")
      text = page.at_css("[data-testid='voucher-print-80mm']").text
      expect(text).to include("Dr Clinic", "Main Cash", "375.00", "Cheque 4411", "Printed by Omar Owner")
      expect(page.at_css("[data-testid='voucher-print-settles']").text).to include(v.payment_allocations.first.settles.invoice_number)
      expect(response.body).not_to include("Balance:")
      expect(page.at_css("table")).to be_nil
    end

    it "prints the A4 document, marked when voided, in Arabic" do
      v = voucher
      v.update_columns(voided_at: Time.current)

      get print_admin_accounting_voucher_path(v, size: "a4", locale: "ar")

      expect_size(response, "a4")
      page = page_for(response)
      expect(page.at_css("html")["dir"]).to eq("rtl")
      expect(page.at_css("[data-testid='voucher-print-a4']").text).to include("سند قبض", v.number, "Dr Clinic")
      expect(page.at_css("[data-testid='print-status-mark']").text).to include("ملغاة")
    end

    it "falls back to A4 for a missing or unknown size" do
      v = voucher
      get print_admin_accounting_voucher_path(v, size: "letter")
      expect_size(response, "a4")
      get print_admin_accounting_voucher_path(v)
      expect_size(response, "a4")
    end

    it "offers both sizes on the show page" do
      v = voucher
      get admin_accounting_voucher_path(v, locale: "en")

      buttons = page_for(response).at_css("[data-testid='print-size-buttons']")
      expect(buttons.at_css("[data-testid='print-80mm']")["href"]).to include(print_admin_accounting_voucher_path(v), "size=80mm")
      expect(buttons.at_css("[data-testid='print-a4']")["href"]).to include("size=a4")
      expect(buttons.at_css("[data-testid='print-a4']")["target"]).to eq("_blank")
    end
  end

  describe "customer invoices" do
    it "prints on an 80mm roll: one block per line, no table" do
      inv = invoice(status: "confirmed")

      get print_admin_sales_customer_invoice_path(inv, size: "80mm", locale: "en")

      expect_size(response, "80mm")
      page = page_for(response)
      expect(page.at_css("table")).to be_nil
      expect(page.at_css("[data-testid='print-letterhead']").text).to include("Bazzar Dent", "Sales invoice", inv.invoice_number)
      expect(page.at_css("[data-testid='print-letterhead']").text).not_to include("Main Branch")
      line = page.at_css("[data-testid='print-line']").text
      expect(line).to include("Composite Kit", "125.00", "375.00")
      expect(page.at_css("[data-testid='print-facts']").text).to include("Dr Clinic", "01000000001", "Omar Owner")
      expect(page.at_css("[data-testid='print-totals']").text).to include("Balance due")
      expect(page.at_css("[data-testid='print-status-mark']")).to be_nil
    end

    it "prints an A4 invoice in Arabic, marked as a draft" do
      inv = invoice

      get print_admin_sales_customer_invoice_path(inv, size: "a4", locale: "ar")

      expect_size(response, "a4")
      page = page_for(response)
      expect(page.at_css("html")["dir"]).to eq("rtl")
      expect(page.at_css("[data-testid='print-letterhead']").text).to include("فاتورة مبيعات", inv.invoice_number)
      expect(page.css("[data-testid='print-lines'] tbody tr").size).to eq(1)
      expect(page.at_css("[data-testid='print-status-mark']").text).to include("مسودة")
      expect(page.at_css("[data-testid='invoice-print-a4']").text).to include("Deliver before noon")
      expect(page.at_css("[data-testid='print-signatures']")).to be_present
    end

    it "shows the company's uploaded logo" do
      setting = CompanySetting.find_or_create_by!(company: company)
      setting.receipt_logo.attach(fixture_file_upload("storefront_product.png", "image/png"))

      get print_admin_sales_customer_invoice_path(invoice, size: "a4", locale: "en")

      expect(page_for(response).at_css("[data-testid='print-letterhead'] img")).to be_present
    end

    it "offers both sizes on the show page" do
      inv = invoice
      get admin_sales_customer_invoice_path(inv, locale: "en")

      buttons = page_for(response).at_css("[data-testid='print-size-buttons']")
      expect(buttons.at_css("[data-testid='print-80mm']")["href"]).to include(print_admin_sales_customer_invoice_path(inv), "size=80mm")
    end

    it "is a 404 for a rep printing another rep's invoice" do
      rep_role = Role.create!(company: company, name: "Sales rep", key: "rep",
                              permissions: %w[dashboard:view customers:manage leads:view leads:manage])
      rep = create(:user, company: company, role: "custom", role_id: rep_role.id)
      inv = invoice
      sign_out owner
      sign_in rep
      expect(::Sales::OwnershipScope.for(rep)).to be_limited

      get print_admin_sales_customer_invoice_path(inv, size: "a4")

      expect(response).to have_http_status(:not_found)
    end
  end

  describe "credit notes" do
    it "prints on an 80mm roll and on A4, naming the invoice it returns against" do
      cn = credit_note

      get print_admin_sales_credit_note_path(cn, size: "80mm", locale: "en")
      expect_size(response, "80mm")
      page = page_for(response)
      expect(page.at_css("[data-testid='print-letterhead']").text).to include("Credit note", cn.credit_note_number)
      expect(page.at_css("[data-testid='print-facts']").text).to include(cn.customer_invoice.invoice_number)
      expect(page.at_css("[data-testid='print-line']").text).to include("Composite Kit", "125.00")

      get print_admin_sales_credit_note_path(cn, size: "a4", locale: "ar")
      expect_size(response, "a4")
      page = page_for(response)
      expect(page.at_css("[data-testid='print-letterhead']").text).to include("فاتورة مرتجع")
      expect(page.at_css("[data-testid='print-totals']").text).to include("125.00")
    end

    it "offers both sizes on the show page" do
      cn = credit_note
      get admin_sales_credit_note_path(cn, locale: "en")

      buttons = page_for(response).at_css("[data-testid='print-size-buttons']")
      expect(buttons.at_css("[data-testid='print-a4']")["href"]).to include(print_admin_sales_credit_note_path(cn), "size=a4")
    end
  end
end
