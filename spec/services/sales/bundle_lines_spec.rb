# frozen_string_literal: true

require "rails_helper"

RSpec.describe Sales::BundleLines do
  let(:company) { create(:company, business_type: "distribution") }
  let(:owner) { create(:user, :owner, company: company) }
  let(:location) { create(:location, company: company) }
  let(:category) { create(:ingredient_category, company: company) }
  let(:tray) { create(:ingredient, company: company, ingredient_category: category, name: "Tray", unit: "kg", selling_price_cents: 12_000) }
  let(:kit) { create(:ingredient, company: company, ingredient_category: category, name: "Kit", unit: "kg", selling_price_cents: 250_000) }
  let(:syringe) { create(:ingredient, company: company, ingredient_category: category, name: "Syringe", unit: "kg", selling_price_cents: 45_000) }
  let(:customer) { create(:customer, company: company) }
  let(:bundle) do
    Bundle.create!(name: "Starter", price_cents: 10_001, bundle_items_attributes: [
      { ingredient_id: tray.id, quantity: 2 }, { ingredient_id: kit.id, quantity: 1 }, { ingredient_id: syringe.id, quantity: 3 }
    ])
  end

  before { Current.company = company; Current.user = owner }

  def new_invoice(**attrs)
    CustomerInvoice.new(customer: customer, user: owner, location: location, invoice_date: Date.current,
                        company: company, status: "draft", **attrs)
  end

  describe ".split" do
    it "adds up to the total exactly, by largest remainder" do
      expect(described_class.split(100, [1, 1, 1])).to eq([34, 33, 33])
      expect(described_class.split(10_001, [24_000, 250_000, 135_000]).sum).to eq(10_001)
    end

    it "splits evenly when every weight is zero" do
      expect(described_class.split(10, [0, 0])).to eq([5, 5])
    end
  end

  describe "on an invoice" do
    let!(:invoice) do
      new_invoice(customer_invoice_lines_attributes: [{ ingredient_id: tray.id, quantity: 1 }],
                  customer_invoice_bundles_attributes: [{ bundle_id: bundle.id, quantity: 2 }]).tap(&:save!).reload
    end

    let(:bundle_lines) { invoice.customer_invoice_lines.select(&:bundled?) }

    it "adds one line per product, quantities × bundles, totalling the bundle price" do
      expect(bundle_lines.map { |l| [l.ingredient, l.quantity.to_i] }).to eq([[tray, 4], [kit, 2], [syringe, 6]])
      expect(bundle_lines.sum(&:line_total_cents)).to eq(20_002)
      expect(invoice.total_cents).to eq(12_000 + 20_002)
      expect(bundle_lines.map(&:list_price_cents)).to eq([12_000, 250_000, 45_000])
      expect(bundle_lines).to all(have_attributes(price_overridden: false))
      ib = invoice.customer_invoice_bundles.first
      expect([ib.name, ib.unit_price_cents]).to eq(["Starter", 10_001])
    end

    it "follows a quantity change and ignores edits sent for a bundle line" do
      ib = invoice.customer_invoice_bundles.first
      line = bundle_lines.first
      invoice.update!(customer_invoice_bundles_attributes: [{ id: ib.id, quantity: 3 }],
                      customer_invoice_lines_attributes: [{ id: line.id, unit_price_pounds: "0.01", quantity: 99 },
                                                          { id: bundle_lines.last.id, _destroy: "1" }])
      invoice.reload
      expect(invoice.customer_invoice_lines.select(&:bundled?).map { |l| l.quantity.to_i }).to eq([6, 3, 9])
      expect(invoice.total_cents).to eq(12_000 + 30_003)
    end

    it "keeps its copied price and products when the bundle changes later" do
      bundle.update!(price_cents: 1, bundle_items_attributes: [{ id: bundle.bundle_items.last.id, _destroy: "1" }])
      ib = invoice.customer_invoice_bundles.first
      invoice.update!(customer_invoice_bundles_attributes: [{ id: ib.id, quantity: 1 }])
      invoice.reload
      expect(invoice.customer_invoice_lines.select(&:bundled?).map(&:ingredient)).to eq([tray, kit, syringe])
      expect(invoice.total_cents).to eq(12_000 + 10_001)
    end

    it "removes the bundle with all its lines" do
      ib = invoice.customer_invoice_bundles.first
      invoice.update!(customer_invoice_bundles_attributes: [{ id: ib.id, _destroy: "1" }])
      invoice.reload
      expect(invoice.customer_invoice_bundles).to be_empty
      expect(invoice.customer_invoice_lines.map(&:ingredient)).to eq([tray])
      expect(invoice.total_cents).to eq(12_000)
    end

    it "deducts each product's stock on confirm" do
      [tray, kit, syringe].each do |ing|
        StockBatch.create!(ingredient: ing, location: location, quantity_received: 50, quantity_remaining: 50,
                           cost_per_unit_cents: 100, received_on: Date.current)
      end
      expect { Sales::ConfirmCustomerInvoiceService.new(invoice, owner).call }
        .to change { StockBatch.where(ingredient: kit).sum(:quantity_remaining) }.by(-2)
        .and change { StockBatch.where(ingredient: tray).sum(:quantity_remaining) }.by(-5)
      expect(invoice.reload.status).to eq("confirmed")
    end
  end

  it "refuses a bundle that is off or outside its dates" do
    bundle.update!(active: false)
    invoice = new_invoice(customer_invoice_bundles_attributes: [{ bundle_id: bundle.id, quantity: 1 }])
    expect(invoice.save).to be(false)
    expect(invoice.errors.full_messages.join).to include("Starter")

    bundle.update!(active: true, ends_on: Date.yesterday)
    expect(new_invoice(customer_invoice_bundles_attributes: [{ bundle_id: bundle.id, quantity: 1 }]).save).to be(false)
  end
end
