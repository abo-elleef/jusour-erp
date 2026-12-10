# frozen_string_literal: true

require "rails_helper"

RSpec.describe Inventory::ProductVariants do
  let(:company) { create(:company, business_type: "distribution") }
  let(:category) { create(:ingredient_category, company: company) }
  let!(:a1) { create(:ingredient, company: company, ingredient_category: category, name: "Parion A1", unit: "pieces", selling_price_cents: 85_000) }
  let!(:a2) { create(:ingredient, company: company, ingredient_category: category, name: "Parion A2", unit: "pieces", selling_price_cents: 85_000) }
  let(:family) { ProductFamily.create!(company: company, name: "Parion", ingredient_category: category) }
  let(:shade) { family.product_options.create!(name: "Shade") }
  let(:values) { shade.add_values!(%w[A1 A2 A3]).index_by(&:name) }

  before { Current.company = company }

  it "links existing products with their values and keeps them unchanged otherwise" do
    described_class.assign!(a1, family: family, value_ids_by_option: { shade.id => values["A1"].id })
    described_class.assign!(a2, family: family, value_ids_by_option: { shade.id => values["A2"].id })

    expect(a1.reload).to have_attributes(product_family_id: family.id, selling_price_cents: 85_000, name: "Parion A1")
    expect(a1.variant_label).to eq("A1")
    expect(family.reload.missing_combinations.map { |c| c.map(&:name) }).to eq([["A3"]])
  end

  it "refuses two variants with the same values" do
    described_class.assign!(a1, family: family, value_ids_by_option: { shade.id => values["A1"].id })

    expect {
      described_class.assign!(a2, family: family, value_ids_by_option: { shade.id => values["A1"].id })
    }.to raise_error(ActiveRecord::RecordInvalid)
    expect(a2.reload.product_family_id).to be_nil
  end

  it "creates missing variants copied from the first one" do
    described_class.assign!(a1, family: family, value_ids_by_option: { shade.id => values["A1"].id })
    a1.ingredient_units.create!(unit: "packs", base_units_per_unit: 10, company: company)
    described_class.assign!(a2, family: family, value_ids_by_option: { shade.id => values["A2"].id })

    result = described_class.generate!(family: family.reload, combinations: family.missing_combinations, price_cents: 90_000)

    created = result.created.sole
    expect(created).to have_attributes(name: "Parion A3", selling_price_cents: 90_000, unit: "pieces",
      ingredient_category_id: category.id, product_family_id: family.id)
    expect(created.variant_label).to eq("A3")
    expect(created.ingredient_units.map(&:unit)).to eq(["packs"])
  end

  it "skips a combination whose name another product already has" do
    create(:ingredient, company: company, ingredient_category: category, name: "Parion A3", unit: "pieces")
    described_class.assign!(a1, family: family, value_ids_by_option: { shade.id => values["A1"].id })

    result = described_class.generate!(family: family.reload, combinations: family.missing_combinations, price_cents: 0)

    # Parion A2 exists outside the family too: it is added with "Add an existing product", not made again.
    expect(result.created).to be_empty
    expect(result.skipped).to eq(["Parion A2", "Parion A3"])
  end

  it "needs a category and unit when the family has no product yet" do
    family.update!(ingredient_category: nil)
    expect {
      described_class.generate!(family: family, combinations: [[values["A1"]]], price_cents: 0)
    }.to raise_error(described_class::Error, "category")
  end

  it "takes a product out of the family and drops its values" do
    described_class.assign!(a1, family: family, value_ids_by_option: { shade.id => values["A1"].id })
    described_class.detach!(a1.reload)

    expect(a1.reload.product_family_id).to be_nil
    expect(IngredientOptionValue.where(ingredient: a1)).to be_empty
    expect(values["A1"].destroy).to be_truthy
  end

  it "blocks removing a value or option a variant uses" do
    described_class.assign!(a1, family: family, value_ids_by_option: { shade.id => values["A1"].id })

    expect(values["A1"].destroy).to be(false)
    expect(shade.reload.destroy).to be(false)
  end

  it "sets one price on every variant" do
    described_class.assign!(a1, family: family, value_ids_by_option: { shade.id => values["A1"].id })
    described_class.assign!(a2, family: family, value_ids_by_option: { shade.id => values["A2"].id })
    described_class.set_price!(family, 99_000)

    expect([a1.reload, a2.reload].map(&:selling_price_cents)).to eq([99_000, 99_000])
  end

  it "keeps the products when the family is deleted" do
    described_class.assign!(a1, family: family, value_ids_by_option: { shade.id => values["A1"].id })
    family.destroy!

    expect(a1.reload.product_family_id).to be_nil
    expect(IngredientOptionValue.count).to eq(0)
  end
end
