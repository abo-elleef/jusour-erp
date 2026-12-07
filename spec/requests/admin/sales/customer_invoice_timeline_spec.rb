# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Customer invoice timeline", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { create(:company, business_type: "distribution") }
  let(:owner) { create(:user, :owner, company: company, name: "Owner Person") }
  let(:location) { create(:location, company: company) }
  let(:category) { create(:ingredient_category, company: company) }
  let!(:ingredient) { create(:ingredient, company: company, ingredient_category: category, name: "Kit", unit: "kg") }
  let(:customer) { create(:customer, company: company, name: "Clinic", customer_type: "commercial") }

  before do
    Current.company = company
    sign_in owner
    StockBatch.create!(ingredient: ingredient, location: location, quantity_received: 100,
      quantity_remaining: 100, cost_per_unit_cents: 1_000, received_on: Date.current)
  end

  def kinds(invoice)
    Sales::CustomerInvoiceTimeline.new(invoice.reload).events.map(&:kind)
  end

  def event(invoice, kind)
    Sales::CustomerInvoiceTimeline.new(invoice.reload).events.find { |e| e.kind == kind }
  end

  it "tells created, edited and confirmed apart, with who did each" do
    post admin_sales_customer_invoices_path, params: {
      commit_action: "draft",
      customer_invoice: { customer_id: customer.id, location_id: location.id, invoice_date: Date.current,
        customer_invoice_lines_attributes: { "0" => { ingredient_id: ingredient.id, quantity: "5", unit: "kg", unit_price_pounds: "20" } } }
    }
    inv = CustomerInvoice.last
    # The starting lines are part of "created", not an edit.
    expect(kinds(inv)).to eq(%i[created])

    line = inv.customer_invoice_lines.first
    patch admin_sales_customer_invoice_path(inv), params: {
      commit_action: "draft",
      customer_invoice: { notes: "Call first",
        customer_invoice_lines_attributes: { "0" => { id: line.id, ingredient_id: ingredient.id, quantity: "7", unit: "kg", unit_price_pounds: "20" } } }
    }
    post confirm_admin_sales_customer_invoice_path(inv)

    expect(kinds(inv)).to eq(%i[created edited confirmed])
    edited = event(inv, :edited)
    expect(edited.user).to eq(owner)
    expect(edited.changes["notes"]).to eq([nil, "Call first"])
    expect(edited.line_changes.first).to include(action: :update, product: "Kit")
    expect(edited.line_changes.first[:quantity].map(&:to_d)).to eq([5, 7].map(&:to_d))
    expect(event(inv, :confirmed).user).to eq(owner)

    get admin_sales_customer_invoice_path(inv, tab: "timeline")
    expect(response.body).to include('id="invoice-timeline"')
    expect(response.body).to include(I18n.t("sales.customer_invoices.timeline.kinds.edited"))
    expect(response.body).to include("Owner Person")
  end

  it "records a payment approval request and its rejection" do
    treasury = Treasury.create!(name: "Wallet", treasury_type: "bank", balance_cents: 0, opening_balance_cents: 0, company: company)
    method = create(:sales_payment_method, company: company, treasury: treasury, name: "Wallet")
    post admin_sales_customer_invoices_path, params: {
      commit_action: "confirm",
      customer_invoice: { customer_id: customer.id, location_id: location.id, invoice_date: Date.current,
        payment_method: "online", sales_payment_method_id: method.id,
        customer_invoice_lines_attributes: { "0" => { ingredient_id: ingredient.id, quantity: "1", unit: "kg", unit_price_pounds: "20" } } }
    }
    inv = CustomerInvoice.last
    expect(inv.status).to eq("pending_payment_confirmation")

    post reject_payment_admin_sales_customer_invoice_path(inv)
    expect(inv.reload.status).to eq("draft")

    expect(kinds(inv)).to eq(%i[created submitted_for_approval payment_rejected])
    expect(event(inv, :payment_rejected).user).to eq(owner)
  end

  it "shows payments by voucher, and a voided voucher as a removed payment" do
    inv = CustomerInvoice.new(company: company, customer: customer, user: owner, location: location, invoice_date: Date.current)
    inv.customer_invoice_lines.build(ingredient: ingredient, quantity: 5, unit: ingredient.unit, unit_price_cents: 2_000)
    inv.save!
    Sales::ConfirmCustomerInvoiceService.new(inv, owner).call
    treasury = Treasury.create!(name: "Cash", treasury_type: "cash_drawer", balance_cents: 0, opening_balance_cents: 0, company: company)

    post admin_accounting_vouchers_path, params: {
      voucher: { direction: Voucher::RECEIPT, treasury_id: treasury.id, amount_pounds: "40", voucher_date: Date.current.to_s },
      settles: "CustomerInvoice:#{inv.id}"
    }
    payment = event(inv, :payment_received)
    expect(payment.user).to eq(owner)
    expect(payment.data[:amount_cents]).to eq(4_000)
    # The paid-amount rise is the voucher's own entry, not a second one.
    expect(kinds(inv).count(:edited)).to eq(0)

    voucher = payment.data[:voucher]
    Current.company = company # the request above resets it
    Audited.audit_class.as_user(owner) { voucher.void!(user: owner, reason: "Typo") }
    expect(kinds(inv)).to include(:payment_removed)
    expect(event(inv, :payment_removed).user).to eq(owner)
  end

  it "falls back to the step columns for invoices older than the audits" do
    inv = CustomerInvoice.new(company: company, customer: customer, user: owner, location: location, invoice_date: Date.current)
    inv.customer_invoice_lines.build(ingredient: ingredient, quantity: 1, unit: ingredient.unit, unit_price_cents: 2_000)
    inv.save!
    inv.audits.delete_all
    inv.update_columns(status: "confirmed", confirmed_at: 1.hour.from_now, dispatched_at: 2.hours.from_now)

    confirmed = event(inv, :confirmed)
    expect(confirmed.user).to be_nil
    expect(confirmed.data[:from_columns]).to be(true)
    expect(kinds(inv)).to eq(%i[created confirmed shipped])

    get admin_sales_customer_invoice_path(inv, tab: "timeline")
    expect(response.body).to include(I18n.t("sales.customer_invoices.timeline.unknown_user"))
  end

  it "logs who attached the payment proof photo" do
    inv = CustomerInvoice.new(company: company, customer: customer, user: owner, location: location, invoice_date: Date.current)
    inv.customer_invoice_lines.build(ingredient: ingredient, quantity: 1, unit: ingredient.unit, unit_price_cents: 2_000)
    inv.save!
    image = Rack::Test::UploadedFile.new(Rails.root.join("spec/fixtures/files/storefront_product.png"), "image/png")

    patch attach_payment_proof_image_admin_sales_customer_invoice_path(inv), params: { customer_invoice: { payment_proof_image: image } }

    expect(event(inv, :payment_proof_attached).user).to eq(owner)
  end

  describe "tabs" do
    let(:inv) do
      invoice = CustomerInvoice.new(company: company, customer: customer, user: owner, location: location, invoice_date: Date.current)
      invoice.customer_invoice_lines.build(ingredient: ingredient, quantity: 1, unit: ingredient.unit, unit_price_cents: 2_000)
      invoice.save!
      invoice
    end

    it "opens on Details, with the lines but not the timeline" do
      get admin_sales_customer_invoice_path(inv)
      expect(response.body).to include("Kit")
      expect(response.body).to include(I18n.t("sales.customer_invoices.tabs.timeline"))
      expect(response.body).not_to include('id="invoice-timeline"')
    end

    it "answers a tab click with just the frame, and keeps actions full-page" do
      get admin_sales_customer_invoice_path(inv, tab: "timeline"),
          headers: { "Turbo-Frame" => Admin::Sales::CustomerInvoicesController::TAB_FRAME }
      expect(response.body).to include('id="invoice-timeline"')
      expect(response.body).not_to include("<aside") # no admin sidebar layout
      expect(response.body).to include('target="_top"')
    end

    it "shows the tickets tab only where the ticket desk runs" do
      tickets_tab = ERB::Util.html_escape(admin_sales_customer_invoice_path(inv, tab: "tickets"))
      get admin_sales_customer_invoice_path(inv)
      expect(response.body).to include(tickets_tab)

      allow(Sales::OwnershipScope).to receive(:applies_to?).and_return(false)
      get admin_sales_customer_invoice_path(inv)
      expect(response.body).not_to include(tickets_tab)
      get admin_sales_customer_invoice_path(inv, tab: "tickets")
      expect(response.body).not_to include('data-testid="invoice-tickets"')
    end

    it "puts who voided it, when and why in the status popover, not a banner" do
      inv.update_columns(status: "void", voided_at: Time.current, voided_by_id: owner.id, void_reason: "Wrong items")
      get admin_sales_customer_invoice_path(inv)
      expect(response.body).to include('data-controller="tooltip"')
      expect(response.body).to include("Wrong items", "Owner Person")
      expect(response.body.scan("Wrong items").size).to eq(1)
    end
  end
end
