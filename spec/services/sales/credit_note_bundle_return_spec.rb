# frozen_string_literal: true

require "rails_helper"

# Returning bundles on a credit note: whole bundles only, at what the customer
# paid (bundle share and invoice discount included), restocking each product.
# A product sold inside a bundle can't come back on its own.
RSpec.describe "Credit note bundle returns" do
  include Devise::Test::IntegrationHelpers

  let(:company) { create(:company, business_type: "distribution") }
  let(:owner) { create(:user, :owner, company: company) }
  let(:location) { create(:location, company: company) }
  let(:category) { create(:ingredient_category, company: company) }
  let(:kit) { create(:ingredient, company: company, ingredient_category: category, name: "Kit", unit: "kg", selling_price_cents: 30_000) }
  let(:tray) { create(:ingredient, company: company, ingredient_category: category, name: "Tray", unit: "kg", selling_price_cents: 10_000) }
  let(:customer) do
    create(:customer, company: company, name: "Clinic", customer_type: "commercial",
                      credit_warning_limit_cents: 10_000_000, credit_hard_limit_cents: 20_000_000)
  end
  # Kit ×2 + Tray ×1 for 300 (list 700).
  let(:bundle) do
    Bundle.create!(name: "Set", price_cents: 30_000, bundle_items_attributes: [
      { ingredient_id: kit.id, quantity: 2 }, { ingredient_id: tray.id, quantity: 1 }
    ])
  end

  before do
    Current.company = company
    Current.user = owner
    [kit, tray].each do |item|
      StockBatch.create!(ingredient: item, location: location, quantity_received: 100, quantity_remaining: 100,
                         cost_per_unit_cents: 1_000, received_on: Date.current)
    end
  end

  # 3 bundles (900) + Tray ×1 loose (100) = 1,000 of goods; 10% off → 900.
  def confirmed_invoice(bundles: 3, **attrs)
    invoice = CustomerInvoice.create!(company: company, customer: customer, user: owner, location: location,
      invoice_date: Date.current, status: "draft",
      customer_invoice_lines_attributes: [{ ingredient_id: tray.id, quantity: 1, unit: "kg", unit_price_cents: 10_000 }],
      customer_invoice_bundles_attributes: [{ bundle_id: bundle.id, quantity: bundles }],
      discount_type: "percentage", discount_percent: 10, **attrs)
    Sales::ConfirmCustomerInvoiceService.new(invoice, owner).call
    invoice.reload
  end

  def error_keys(note)
    note.validate
    note.errors.details[:base].map { |detail| detail[:error] }
  end

  def credit_note(invoice, bundles: [], lines: [], status: "draft")
    invoice_bundle = invoice.customer_invoice_bundles.first
    CreditNote.new(company: company, customer: customer, user: owner, location: location, customer_invoice: invoice,
      credit_note_date: Date.current, status: status, restock: true,
      credit_note_bundles_attributes: bundles.map { |qty| { customer_invoice_bundle_id: invoice_bundle.id, quantity: qty } },
      credit_note_lines_attributes: lines)
  end

  it "credits a whole bundle at what was paid and restocks each product" do
    invoice = confirmed_invoice
    paid = invoice.customer_invoice_lines.select(&:bundled?).sum { |l| l.line_total_cents - l.discount_share_cents }
    expect(paid).to eq(81_000) # 900 less its 10%

    note = credit_note(invoice, bundles: [1])
    note.save!
    expect(note.total_cents).to eq(27_000)
    expect(note.credit_note_lines.map { |l| [l.ingredient.name, l.quantity.to_i] }).to contain_exactly(["Kit", 2], ["Tray", 1])

    kit_before = kit.ingredient_locations.find_by(location: location).quantity_on_hand
    ar_before = customer.reload.ar_balance_cents
    Sales::ConfirmCreditNoteService.new(note, owner).call

    expect(kit.ingredient_locations.find_by(location: location).reload.quantity_on_hand).to eq(kit_before + 2)
    expect(customer.reload.ar_balance_cents).to eq(ar_before - 27_000)
  end

  it "adds up to exactly what was paid when the bundles come back in pieces" do
    invoice = confirmed_invoice(discount_percent: 7) # 1,000 → 930; bundles' share is not a round third
    paid = invoice.customer_invoice_lines.select(&:bundled?).sum { |l| l.line_total_cents - l.discount_share_cents }

    totals = [1, 1, 1].map { |qty| credit_note(invoice, bundles: [qty]).tap(&:save!).total_cents }
    expect(totals.sum).to eq(paid)
  end

  it "credits half of what was paid for one of two bundles, never a cent over" do
    invoice = confirmed_invoice(bundles: 2, discount_type: "fixed_amount", discount_amount_pounds: "33.33")
    paid = invoice.customer_invoice_lines.select(&:bundled?).sum { |l| l.line_total_cents - l.discount_share_cents }

    first = credit_note(invoice, bundles: [1]).tap(&:save!)
    expect(first.total_cents).to eq((paid / 2r).round)
    expect(first.credit_note_lines.sum(&:line_total_cents)).to eq(first.total_cents)
    expect(credit_note(invoice, bundles: [1]).tap(&:save!).total_cents + first.total_cents).to eq(paid)
  end

  it "refuses more bundles than are left to return; a void note gives them back" do
    invoice = confirmed_invoice(bundles: 2)
    expect(credit_note(invoice, bundles: [3])).not_to be_valid

    first = credit_note(invoice, bundles: [2]).tap(&:save!)
    second = credit_note(invoice, bundles: [1])
    expect(error_keys(second)).to eq([:bundle_over_returned])

    first.update!(status: "void")
    expect(credit_note(invoice, bundles: [1])).to be_valid
  end

  it "won't take a product sold inside a bundle back on its own, beyond what was sold loose" do
    invoice = confirmed_invoice
    kit_alone = credit_note(invoice, lines: [{ ingredient_id: kit.id, quantity: 1, unit: "kg", unit_price_pounds: "100" }])
    expect(error_keys(kit_alone)).to eq([:bundled_product_alone])

    one_tray = credit_note(invoice, lines: [{ ingredient_id: tray.id, quantity: 1, unit: "kg", unit_price_pounds: "90" }])
    expect(one_tray).to be_valid
    two_trays = credit_note(invoice, lines: [{ ingredient_id: tray.id, quantity: 2, unit: "kg", unit_price_pounds: "90" }])
    expect(error_keys(two_trays)).to eq([:bundled_product_over_loose])
  end

  it "refuses a bundle from another invoice" do
    invoice = confirmed_invoice
    other = confirmed_invoice
    note = credit_note(invoice, bundles: [1])
    note.customer_invoice = other
    expect(error_keys(note)).to eq([:bundle_not_on_invoice])
  end

  describe "the form", type: :request do
    before { sign_in owner }

    it "offers the invoice's bundles and prices loose products from loose lines only" do
      invoice = confirmed_invoice
      get new_admin_sales_credit_note_path

      form = Nokogiri::HTML(response.body).at_css("form[data-customer-invoice-lines-invoice-bundles-value]")
      offered = JSON.parse(form["data-customer-invoice-lines-invoice-bundles-value"])
      invoice_bundle = invoice.customer_invoice_bundles.first
      expect(offered[invoice.id]).to eq([[I18n.t("sales.credit_notes.form.bundle_left", name: "Set", count: 3), invoice_bundle.id]])
      expect(JSON.parse(form["data-customer-invoice-lines-bundles-value"]).dig(invoice_bundle.id, "price")).to eq(270.0)
      prices = JSON.parse(form["data-customer-invoice-lines-invoice-prices-value"])
      expect(prices.dig(invoice.id, tray.id, "kg")).to eq(90.0)
      expect(prices.dig(invoice.id, kit.id)).to be_nil
    end

    it "gives a searched invoice's bundles and paid prices on demand, as the form ships them" do
      invoice = confirmed_invoice

      get invoice_data_admin_sales_credit_notes_path(invoice_id: invoice.id)

      data = JSON.parse(response.body)
      invoice_bundle = invoice.customer_invoice_bundles.first
      expect(data.dig("invoice_bundles", invoice.id)).to eq(
        [[I18n.t("sales.credit_notes.form.bundle_left", name: "Set", count: 3), invoice_bundle.id]]
      )
      expect(data.dig("bundles", invoice_bundle.id, "price")).to eq(270.0)
      expect(data.dig("prices", invoice.id, tray.id, "kg")).to eq(90.0)
    end

    it "leaves out what the draft being edited returns itself when counting what is left" do
      invoice = confirmed_invoice
      note = credit_note(invoice, bundles: [2])
      note.save!

      get invoice_data_admin_sales_credit_notes_path(invoice_id: invoice.id)
      expect(JSON.parse(response.body).dig("invoice_bundles", invoice.id, 0, 0))
        .to eq(I18n.t("sales.credit_notes.form.bundle_left", name: "Set", count: 1))

      get invoice_data_admin_sales_credit_notes_path(invoice_id: invoice.id, credit_note_id: note.id)
      expect(JSON.parse(response.body).dig("invoice_bundles", invoice.id, 0, 0))
        .to eq(I18n.t("sales.credit_notes.form.bundle_left", name: "Set", count: 3))
    end

    it "saves a returned bundle and shows it with its products" do
      invoice = confirmed_invoice
      post admin_sales_credit_notes_path, params: { commit_action: "confirm", credit_note: {
        customer_id: customer.id, location_id: location.id, customer_invoice_id: invoice.id,
        credit_note_date: Date.current, restock: "1",
        credit_note_bundles_attributes: { "0" => { customer_invoice_bundle_id: invoice.customer_invoice_bundles.first.id, quantity: "1" } }
      } }

      note = CreditNote.order(:created_at).last
      expect(note).to have_attributes(status: "confirmed", total_cents: 27_000)
      follow_redirect!
      expect(response.body).to include("Set").and include("Kit").and include("Tray")
    end
  end
end
