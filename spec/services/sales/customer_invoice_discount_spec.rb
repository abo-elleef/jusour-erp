# frozen_string_literal: true

require "rails_helper"

# Invoice-level discount on customer invoices: off the goods (bundles included),
# never the delivery fee; shared across lines so per-product reports and
# returns use what was actually paid.
RSpec.describe "Customer invoice discount" do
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
  let(:courier) { create(:shipping_company, company: company) }

  before do
    Current.company = company
    Current.user = owner
    [kit, tray].each do |item|
      StockBatch.create!(ingredient: item, location: location, quantity_received: 100, quantity_remaining: 100,
                         cost_per_unit_cents: 1_000, received_on: Date.current)
    end
  end

  # Kit 2 × 300 + Tray 1 × 100 = 700 of goods.
  def draft(**attrs)
    CustomerInvoice.create!(company: company, customer: customer, user: owner, location: location,
      invoice_date: Date.current, status: "draft",
      customer_invoice_lines_attributes: [{ ingredient_id: kit.id, quantity: 2, unit: "kg", unit_price_cents: 30_000 },
                                          { ingredient_id: tray.id, quantity: 1, unit: "kg", unit_price_cents: 10_000 }],
      **attrs)
  end

  describe "totals" do
    it "takes a percentage off the goods and shares it across the lines" do
      invoice = draft(discount_type: "percentage", discount_percent: 10)

      expect(invoice).to have_attributes(subtotal_cents: 70_000, discount_cents: 7_000, total_cents: 63_000)
      lines = invoice.customer_invoice_lines.sort_by(&:line_total_cents)
      expect(lines.map(&:discount_share_cents)).to eq([1_000, 6_000])
      expect(lines.map(&:net_line_total_cents)).to eq([9_000, 54_000])
      expect(lines.last.net_unit_price_cents).to eq(27_000)
    end

    it "caps a fixed amount at the goods and never touches the delivery fee" do
      invoice = draft(discount_type: "fixed_amount", discount_amount_pounds: "1000",
                      fulfillment_method: "delivery", shipping_company: courier,
                      delivery_fee_pounds: "50", standard_delivery_fee_pounds: "50")

      expect(invoice).to have_attributes(discount_cents: 70_000, total_cents: 5_000)
      expect(invoice.customer_invoice_lines.sum(&:discount_share_cents)).to eq(70_000)
    end

    it "clears the discount when switched back to none, and stays exact after edits" do
      invoice = draft(discount_type: "fixed_amount", discount_amount_pounds: "33.33")
      expect(invoice.customer_invoice_lines.sum(&:discount_share_cents)).to eq(3_333)

      invoice.update!(discount_type: "", discount_notes: "old")
      expect(invoice.reload).to have_attributes(discount_cents: 0, discount_amount_cents: 0, discount_notes: nil, total_cents: 70_000)
      expect(invoice.customer_invoice_lines.map(&:discount_share_cents)).to all(eq(0))
    end

    it "refuses a percentage above 100 or a fixed amount of zero" do
      expect(CustomerInvoice.new(discount_type: "percentage", discount_percent: 120).tap(&:validate).errors[:discount_percent]).to be_present
      expect(CustomerInvoice.new(discount_type: "fixed_amount", discount_amount_pounds: "").tap(&:validate).errors[:discount_amount_cents]).to be_present
    end

    it "includes bundles in the discount" do
      bundle = Bundle.create!(name: "Set", price_cents: 30_000, bundle_items_attributes: [
        { ingredient_id: kit.id, quantity: 1 }, { ingredient_id: tray.id, quantity: 1 }
      ])
      invoice = draft(discount_type: "percentage", discount_percent: 10,
                      customer_invoice_bundles_attributes: [{ bundle_id: bundle.id, quantity: 1 }])

      expect(invoice).to have_attributes(subtotal_cents: 100_000, discount_cents: 10_000, total_cents: 90_000)
      bundled = invoice.customer_invoice_lines.select(&:bundled?)
      expect(bundled.sum(&:line_total_cents)).to eq(30_000)
      expect(bundled.sum(&:discount_share_cents)).to eq(3_000)
    end
  end

  describe "confirming" do
    it "charges the customer and books revenue after the discount" do
      invoice = draft(discount_type: "percentage", discount_percent: 10)
      Sales::ConfirmCustomerInvoiceService.new(invoice, owner).call

      expect(customer.reload.ar_balance_cents).to eq(63_000)
      entry = JournalEntry.where(company: company).order(:created_at).last
      expect(entry.lines.sum(&:credit_cents)).to eq(63_000)
    end
  end

  describe "sales report" do
    it "shows per-product revenue after the discount, and how much was given" do
      invoice = draft(discount_type: "percentage", discount_percent: 10)
      Sales::ConfirmCustomerInvoiceService.new(invoice, owner).call

      report = Sales::SalesReportService.new(Date.current, Date.current)
      expect(report.by_product.to_h { |row| [row.name, row.revenue_cents] }).to eq("Kit" => 54_000, "Tray" => 9_000)
      expect(report.by_product.sum(&:revenue_cents)).to eq(report.summary[:gross_sales_cents])
      expect(report.summary).to include(discount_cents: 7_000, bundle_saving_cents: 0)
    end

    it "counts bundle savings against the products' normal prices" do
      bundle = Bundle.create!(name: "Set", price_cents: 30_000, bundle_items_attributes: [
        { ingredient_id: kit.id, quantity: 1 }, { ingredient_id: tray.id, quantity: 1 }
      ])
      invoice = draft(customer_invoice_bundles_attributes: [{ bundle_id: bundle.id, quantity: 2 }])
      Sales::ConfirmCustomerInvoiceService.new(invoice, owner).call

      expect(Sales::SalesReportService.new(Date.current, Date.current).summary[:bundle_saving_cents]).to eq(20_000)
    end
  end

  describe "credit note form", type: :request do
    it "offers the price actually paid on each invoice" do
      invoice = draft(discount_type: "percentage", discount_percent: 10)
      Sales::ConfirmCustomerInvoiceService.new(invoice, owner).call
      sign_in owner

      get new_admin_sales_credit_note_path

      attr = "data-customer-invoice-lines-invoice-prices-value"
      prices = JSON.parse(Nokogiri::HTML(response.body).at_css("form[#{attr}]")[attr])
      expect(prices.dig(invoice.id, kit.id, "kg")).to eq(270.0)
      expect(prices.dig(invoice.id, tray.id, "kg")).to eq(90.0)
    end
  end
end
