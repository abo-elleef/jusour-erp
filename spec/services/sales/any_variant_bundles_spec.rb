# frozen_string_literal: true

require "rails_helper"

# A bundle item can be "any version" of a product family: the rep picks the
# versions on the invoice (units must add up to per bundle × bundles), and a
# credit note returns picked versions, capped at what is left of each.
RSpec.describe "Any-version bundle items" do
  let(:company) { create(:company, business_type: "distribution") }
  let(:owner) { create(:user, :owner, company: company) }
  let(:location) { create(:location, company: company) }
  let(:category) { create(:ingredient_category, company: company) }
  let(:customer) do
    create(:customer, company: company, customer_type: "commercial",
                      credit_warning_limit_cents: 10_000_000, credit_hard_limit_cents: 20_000_000)
  end
  let(:family) { ProductFamily.create!(company: company, name: "Parion", ingredient_category: category) }
  let(:shade) { family.product_options.create!(name: "Shade") }
  let(:values) { shade.add_values!(%w[A1 A2 A3]).index_by(&:name) }
  let!(:a1) { variant("A1") }
  let!(:a2) { variant("A2") }
  let!(:a3) { variant("A3") }
  let(:bond) { create(:ingredient, company: company, ingredient_category: category, name: "Bond", unit: "pieces", selling_price_cents: 50_000) }
  # 4 × any Parion (usual price 850) + 1 Bond (500) for 4,000.
  let(:bundle) do
    Bundle.create!(name: "Mega", price_cents: 400_000, bundle_items_attributes: [
      { target: "#{ProductFamily::OPTION_PREFIX}#{family.id}", quantity: 4 }, { target: bond.id, quantity: 1 }
    ])
  end

  before { Current.company = company; Current.user = owner }

  def variant(name)
    item = create(:ingredient, company: company, ingredient_category: category, name: "Parion #{name}", unit: "pieces", selling_price_cents: 85_000)
    Inventory::ProductVariants.assign!(item, family: family, value_ids_by_option: { shade.id => values[name].id })
    item
  end

  def picks(hash) = { family.id => hash.transform_keys(&:id) }.to_json

  def invoice_with(quantity:, picked:)
    CustomerInvoice.new(company: company, customer: customer, user: owner, location: location, invoice_date: Date.current,
                        status: "draft", customer_invoice_bundles_attributes: [
                          { bundle_id: bundle.id, quantity: quantity, variant_picks_json: picks(picked) }
                        ])
  end

  describe "the bundle" do
    it "lists the family at its usual price and names it as any version" do
      expect(bundle.list_price_cents).to eq(4 * 85_000 + 50_000)
      expect(bundle.bundle_items.map(&:display_name)).to include(I18n.t("sales.bundles.any_variant", name: "Parion"))
    end

    it "refuses a fixed product that is also a version of a family item" do
      other = Bundle.new(name: "Clash", price_cents: 1, bundle_items_attributes: [
        { target: "#{ProductFamily::OPTION_PREFIX}#{family.id}", quantity: 1 }, { target: a1.id, quantity: 1 }
      ])
      expect(other).not_to be_valid
    end
  end

  describe "on an invoice" do
    it "is invalid until the picks add up to per bundle × bundles" do
      invoice = invoice_with(quantity: 2, picked: { a1 => 3, a2 => 4 })
      expect(invoice).not_to be_valid
      expect(invoice.errors.full_messages.join).to include("Parion")
    end

    it "refuses a product that is not a version of the family" do
      invoice = invoice_with(quantity: 1, picked: { a1 => 3 })
      invoice.customer_invoice_bundles.first.variant_picks_json = { family.id => { a1.id => 3, bond.id => 1 } }.to_json
      expect(invoice).not_to be_valid
    end

    it "adds a line per picked version and the fixed products, totalling the bundle price" do
      invoice = invoice_with(quantity: 2, picked: { a1 => 3, a2 => 5 })
      invoice.save!
      lines = invoice.reload.customer_invoice_lines
      expect(lines.map { |l| [l.ingredient.name, l.quantity.to_i] }).to contain_exactly(["Bond", 2], ["Parion A1", 3], ["Parion A2", 5])
      expect(lines.sum(&:line_total_cents)).to eq(800_000)
      expect(lines.select { |l| l.bundle_family_id == family.id }.map(&:ingredient)).to contain_exactly(a1, a2)
      expect(lines.find { |l| l.ingredient == bond }.line_total_cents).to be_positive
    end

    it "asks again when the bundle count changes, and rebuilds the lines from the new picks" do
      invoice = invoice_with(quantity: 2, picked: { a1 => 3, a2 => 5 })
      invoice.save!
      invoice.reload
      ib = invoice.customer_invoice_bundles.to_a.first
      ib.quantity = 3
      expect(invoice).not_to be_valid

      ib.variant_picks_json = picks({ a1 => 6, a3 => 6 })
      invoice.save!
      lines = invoice.reload.customer_invoice_lines
      expect(lines.map { |l| [l.ingredient.name, l.quantity.to_i] }).to contain_exactly(["Bond", 3], ["Parion A1", 6], ["Parion A3", 6])
      expect(lines.sum(&:line_total_cents)).to eq(1_200_000)
    end
  end

  describe "on a credit note" do
    let(:invoice) do
      invoice_with(quantity: 2, picked: { a1 => 3, a2 => 5 }).tap(&:save!).tap { |i| i.update_column(:status, "confirmed") }.reload
    end
    let(:invoice_bundle) { invoice.customer_invoice_bundles.first }

    def credit_note(picked)
      CreditNote.new(company: company, customer: customer, customer_invoice: invoice, credit_note_date: Date.current,
                     location: location, user: owner, credit_note_bundles_attributes: [
                       { customer_invoice_bundle_id: invoice_bundle.id, quantity: 1, variant_picks_json: picks(picked) }
                     ])
    end

    it "needs the units of one bundle, of versions that were sold and are left to return" do
      expect(credit_note({ a2 => 3 })).not_to be_valid
      expect(credit_note({ a1 => 4 })).not_to be_valid
      expect(credit_note({ a3 => 4 })).not_to be_valid
      expect(credit_note({ a2 => 4 })).to be_valid
    end

    it "credits half the bundles' price for one of two, and the rest on a second return" do
      first = credit_note({ a2 => 4 }).tap(&:save!)
      expect(first.reload.credit_note_lines.map { |l| [l.ingredient.name, l.quantity.to_i] }).to contain_exactly(["Bond", 1], ["Parion A2", 4])
      expect(first.credit_note_lines.sum(&:line_total_cents)).to eq(400_000)
      first.update_column(:status, "confirmed")

      expect(credit_note({ a2 => 2, a1 => 2 })).not_to be_valid # one A2 left
      second = credit_note({ a2 => 1, a1 => 3 }).tap(&:save!)
      expect(second.reload.credit_note_lines.sum(&:line_total_cents)).to eq(400_000)
    end
  end
end
