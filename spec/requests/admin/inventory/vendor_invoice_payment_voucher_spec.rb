# frozen_string_literal: true

require "rails_helper"

# Paying a supplier invoice issues a payment voucher. The invoice page has to
# render those — nothing rendered
# this section with a payment on it before, which is how `payment.payment_date`
# survived the change to vouchers.
RSpec.describe "Paying a supplier invoice", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company)  { Current.company }
  let(:owner)    { create(:user, :owner, company: company) }
  let(:location) { create(:location, company: company) }
  let(:supplier) { Supplier.create!(name: "Fresh Farms", lead_time_days: 2, company: company) }
  let(:treasury) do
    Treasury.create!(name: "Main Safe", treasury_type: "safe", opening_balance_cents: 100_000,
                     balance_cents: 100_000, company: company)
  end
  let(:ingredient) do
    create(:ingredient, company: company,
           ingredient_category: create(:ingredient_category, company: company),
           name: "Tomatoes", unit: "kg")
  end
  let(:invoice) do
    inv = VendorInvoice.new(supplier: supplier, user: owner, location: location,
                            invoice_number: "INV-9100", invoice_date: Date.current,
                            received_on: Date.current, company: company)
    inv.vendor_invoice_lines.build(ingredient: ingredient, quantity: 10, line_total_cents: 5_000)
    inv.save!
    Accounting::SupplierApLedgerService.record_invoice!(invoice: inv, user: owner)
    inv.reload
  end

  before { sign_in owner }

  def pay!(amount_cents)
    Accounting::RecordVendorInvoicePaymentService.new(
      vendor_invoice: invoice, user: owner, treasury: treasury,
      amount_cents: amount_cents, payment_date: Date.current
    ).call
  end

  it "shows the voucher on the invoice page, with a link to the document" do
    voucher = pay!(5_000)

    get admin_inventory_vendor_invoice_path(invoice)

    expect(response).to have_http_status(:ok)
    expect(response.body).to include(voucher.number)
    expect(response.body).to include(admin_accounting_voucher_path(voucher))
  end

  it "links to a voucher for the supplier's account, not for this invoice" do
    get admin_inventory_vendor_invoice_path(invoice)

    link = new_admin_accounting_voucher_path(direction: Voucher::PAYMENT, party: "Supplier:#{supplier.id}")
    expect(response.body).to include(ERB::Util.html_escape(link))
    expect(response.body).not_to include("VendorInvoice:#{invoice.id}")
  end

  it "refuses a voucher aimed at one supplier invoice" do
    expect do
      post admin_accounting_vouchers_path, params: {
        voucher: { direction: Voucher::PAYMENT, treasury_id: treasury.id, amount_pounds: "50.00", voucher_date: Date.current.to_s },
        voucher_for: "document", settles: "VendorInvoice:#{invoice.id}"
      }
    end.not_to change(Voucher, :count)
    expect(response).to have_http_status(:unprocessable_entity)
  end

  it "no longer routes a payment through the invoice" do
    expect { Rails.application.routes.recognize_path("/admin/inventory/vendor_invoices/#{invoice.id}/record_payment", method: :post) }
      .to raise_error(ActionController::RoutingError)
  end

  it "renders the page when the invoice has no payments yet" do
    invoice
    get admin_inventory_vendor_invoice_path(invoice)
    expect(response).to have_http_status(:ok)
  end
end
