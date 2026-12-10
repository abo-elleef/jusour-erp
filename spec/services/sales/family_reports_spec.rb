# frozen_string_literal: true

require "rails_helper"

# Product families in reporting: the sales report's By family tab and the
# family page's stock table.
RSpec.describe "Product family reporting" do
  let(:company) { create(:company, business_type: "distribution") }
  let(:user) { create(:user, :owner, company: company) }
  let(:location) { create(:location, company: company) }
  let(:category) { create(:ingredient_category, company: company) }
  let(:customer) { create(:customer, company: company) }
  let(:family) { ProductFamily.create!(company: company, name: "Parion", ingredient_category: category) }
  let(:shade) { family.product_options.create!(name: "Shade") }
  let(:values) { shade.add_values!(%w[A1 A2 A3]).index_by(&:name) }
  let!(:a1) { variant("A1") }
  let!(:a2) { variant("A2") }
  let!(:a3) { variant("A3") }

  before { Current.company = company; Current.user = user }

  def variant(name)
    item = create(:ingredient, company: company, ingredient_category: category, name: "Parion #{name}", unit: "pieces", selling_price_cents: 1_000)
    Inventory::ProductVariants.assign!(item, family: family, value_ids_by_option: { shade.id => values[name].id })
    item
  end

  def sell(lines)
    inv = CustomerInvoice.new(company: company, customer: customer, user: user, location: location,
                              invoice_date: Date.current, status: "historical")
    lines.each { |item, qty| inv.customer_invoice_lines.build(ingredient: item, quantity: qty, unit: "pieces", unit_price_cents: 1_000) }
    inv.save!
  end

  it "sums sales per family with each version's share, unsold versions at zero" do
    sell(a1 => 3, a2 => 1)

    service = Sales::SalesReportService.new(Date.current, Date.current)
    expect(service.families?).to be(true)
    row = service.by_family.sole
    expect([row.name, row.units.to_i, row.revenue_cents]).to eq(["Parion", 4, 4_000])
    expect(row.variants.map { |v| [v.label, v.units.to_i, v.share.to_f] }).to eq([["A1", 3, 75.0], ["A2", 1, 25.0], ["A3", 0, 0.0]])
  end

  it "suggests an order up to max when a version is at or below its reorder level" do
    IngredientLocation.find_or_initialize_by(ingredient: a1, location: location)
      .update!(quantity_on_hand: 2, reorder_threshold: 5, max_quantity: 20)
    IngredientLocation.find_or_initialize_by(ingredient: a2, location: location)
      .update!(quantity_on_hand: 9, reorder_threshold: 5, max_quantity: 20)
    IngredientLocation.find_or_initialize_by(ingredient: a3, location: location)
      .update!(quantity_on_hand: 1, reorder_threshold: 4, max_quantity: 0)
    sell(a1 => 7)

    stock = Inventory::FamilyStock.new(family).call
    expect(stock.locations).to eq([location])
    rows = stock.rows.index_by(&:variant)
    expect([rows[a1].suggested.to_i, rows[a1].low?, rows[a1].sold.to_i]).to eq([18, true, 7])
    expect([rows[a2].suggested.to_i, rows[a2].low?]).to eq([0, false])
    expect(rows[a3].suggested.to_i).to eq(7) # no max: up to twice the reorder level
    expect(stock.totals_by_location[location.id].to_i).to eq(12)
  end
end
