# frozen_string_literal: true

require "rails_helper"

RSpec.describe Bundle do
  let(:company) { create(:company, business_type: "distribution") }
  let(:category) { create(:ingredient_category, company: company) }
  let(:a) { create(:ingredient, company: company, ingredient_category: category, selling_price_cents: 1_000) }
  let(:b) { create(:ingredient, company: company, ingredient_category: category, selling_price_cents: 500) }

  before { Current.company = company }

  it "needs at least one product" do
    bundle = described_class.new(name: "Empty", price_cents: 100)
    expect(bundle).not_to be_valid
    expect(bundle.errors.details[:bundle_items]).to include(error: :too_few)
  end

  # One product at its own price is how the distribution vertical runs an offer.
  it "allows a single product as an offer" do
    bundle = described_class.new(name: "Offer", price_cents: 100, bundle_items_attributes: [{ ingredient_id: a.id, quantity: 1 }])
    expect(bundle).to be_valid
  end

  it "refuses the same product twice" do
    bundle = described_class.new(name: "Twice", price_cents: 100, bundle_items_attributes: [
      { ingredient_id: a.id, quantity: 1 }, { ingredient_id: a.id, quantity: 1 }
    ])
    expect(bundle).not_to be_valid
    expect(bundle.errors[:bundle_items]).to be_present
  end

  it "knows its list price, saving and availability" do
    bundle = described_class.create!(name: "Set", price_cents: 1_800, starts_on: Date.tomorrow,
      bundle_items_attributes: [{ ingredient_id: a.id, quantity: 1 }, { ingredient_id: b.id, quantity: 2 }])
    expect(bundle.list_price_cents).to eq(2_000)
    expect(bundle.saving_cents).to eq(200)
    expect(bundle.availability).to eq("scheduled")
    expect(described_class.available_on(Date.current)).not_to include(bundle)
    expect(described_class.available_on(Date.tomorrow)).to include(bundle)
  end

  it "can't be deleted once it is on an invoice" do
    owner = create(:user, :owner, company: company)
    Current.user = owner
    bundle = described_class.create!(name: "Set", price_cents: 1_800,
      bundle_items_attributes: [{ ingredient_id: a.id, quantity: 1 }, { ingredient_id: b.id, quantity: 2 }])
    CustomerInvoice.create!(customer: create(:customer, company: company), user: owner, location: create(:location, company: company),
      invoice_date: Date.current, company: company, customer_invoice_bundles_attributes: [{ bundle_id: bundle.id, quantity: 1 }])
    expect(bundle.destroy).to be(false)
    expect(described_class.exists?(bundle.id)).to be(true)
  end
end
