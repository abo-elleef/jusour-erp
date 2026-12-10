# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Admin::Inventory product families", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { create(:company, business_type: "distribution") }
  let(:owner) { create(:user, :owner, company: company) }
  let!(:location) { create(:location, company: company) }
  let(:category) { create(:ingredient_category, company: company) }
  let!(:a1) { create(:ingredient, company: company, ingredient_category: category, name: "Parion A1", unit: "pieces", selling_price_cents: 85_000) }
  let!(:a2) { create(:ingredient, company: company, ingredient_category: category, name: "Parion A2", unit: "pieces", selling_price_cents: 85_000) }

  before do
    Current.company = company
    sign_in owner
  end

  it "creates a family with its first option, adds products and new variants, and lists it" do
    get new_admin_inventory_product_family_path
    expect(response).to have_http_status(:ok)

    post admin_inventory_product_families_path, params: { product_family: {
      name: "Parion", ingredient_category_id: category.id, active: "1", option_name: "Shade", option_values: "A1, A2\nA3"
    } }
    family = ProductFamily.last
    expect(response).to redirect_to(admin_inventory_product_family_path(family))
    shade = family.product_options.sole
    expect(shade.product_option_values.map(&:name)).to eq(%w[A1 A2 A3])
    value = shade.product_option_values.index_by(&:name)

    post admin_inventory_product_family_variants_path(family), params: { variant: { ingredient_id: a1.id, values: { shade.id => value["A1"].id } } }
    post admin_inventory_product_family_variants_path(family), params: { variant: { ingredient_id: a2.id, values: { shade.id => value["A2"].id } } }
    expect(family.variants.count).to eq(2)

    get admin_inventory_product_family_path(family)
    expect(response.body).to include("Parion A3") # offered as a missing combination

    post generate_admin_inventory_product_family_path(family), params: {
      combinations: [ProductFamily.combination_key([value["A3"].id])], price_pounds: "900"
    }
    a3 = Ingredient.find_by!(name: "Parion A3")
    expect(a3).to have_attributes(product_family_id: family.id, selling_price_cents: 90_000)

    patch prices_admin_inventory_product_family_path(family), params: { price_pounds: "950" }
    expect(family.variants.pluck(:selling_price_cents).uniq).to eq([95_000])

    get admin_inventory_product_families_path(q: "parion a2")
    expect(response.body).to include(admin_inventory_product_family_path(family))
    get admin_inventory_product_families_path(sort: "variants", dir: "desc", status: "active")
    expect(response).to have_http_status(:ok)

    get admin_inventory_ingredient_path(a1)
    expect(response.body).to include(admin_inventory_product_family_path(family))
  end

  it "edits options and values, and takes a product out" do
    family = ProductFamily.create!(company: company, name: "Parion")
    shade = family.product_options.create!(name: "Shade")
    shade.add_values!(%w[A1 A2])
    Inventory::ProductVariants.assign!(a1, family: family, value_ids_by_option: { shade.id => shade.product_option_values.first.id })
    preset = OptionPreset.create!(company: company, name: "Bleach", values: %w[BL1 BL2])

    patch admin_inventory_product_family_option_path(family, shade), params: { product_option: { name: "Colour", values: "A3", preset_id: preset.id } }
    expect(shade.reload.name).to eq("Colour")
    expect(shade.product_option_values.map(&:name)).to eq(%w[A1 A2 A3 BL1 BL2])

    a2_value = shade.product_option_values.find_by!(name: "A2")
    delete value_admin_inventory_product_family_option_path(family, shade, value_id: a2_value.id)
    expect(ProductOptionValue.exists?(a2_value.id)).to be(false)

    used = shade.product_option_values.find_by!(name: "A1")
    delete value_admin_inventory_product_family_option_path(family, shade, value_id: used.id)
    expect(ProductOptionValue.exists?(used.id)).to be(true)

    post admin_inventory_product_family_options_path(family), params: { product_option: { name: "Pack", values: "4g, capsule" } }
    pack = family.product_options.find_by!(name: "Pack")
    patch admin_inventory_product_family_variant_path(family, a1), params: { variant: { values: { shade.id => used.id, pack.id => pack.product_option_values.first.id } } }
    expect(a1.reload.variant_label).to eq("A1 · 4g")

    delete admin_inventory_product_family_variant_path(family, a1)
    expect(a1.reload.product_family_id).to be_nil

    delete admin_inventory_product_family_path(family)
    expect(ProductFamily.exists?(family.id)).to be(false)
  end

  it "manages saved value lists" do
    get admin_inventory_option_presets_path
    expect(response).to have_http_status(:ok)
    post admin_inventory_option_presets_path, params: { option_preset: { name: "Sizes", values_text: "S\nM, L" } }
    preset = OptionPreset.last
    expect(preset.values).to eq(%w[S M L])
    get edit_admin_inventory_option_preset_path(preset)
    expect(response).to have_http_status(:ok)
    patch admin_inventory_option_preset_path(preset), params: { option_preset: { values_text: "S M" } }
    expect(preset.reload.values).to eq(["S M"])
    delete admin_inventory_option_preset_path(preset)
    expect(OptionPreset.count).to eq(0)
  end

  it "groups existing products from the review page" do
    get admin_inventory_variant_grouping_index_path
    expect(response.body).to include("Parion A1", "Parion A2")

    post admin_inventory_variant_grouping_index_path, params: { groups: { "0" => {
      approve: "1", family_name: "Parion", option_name: "Shade",
      members: { a1.id => { include: "1", value: "A1" }, a2.id => { include: "1", value: "A2" } }
    } } }

    family = ProductFamily.find_by!(name: "Parion")
    expect(family.variants.order(:name).map(&:variant_label)).to eq(%w[A1 A2])
    expect(family.ingredient_category).to eq(category)
    expect(flash[:notice]).to be_present
  end

  it "shows groups of active products first and the rest under the inactive tab" do
    old1 = create(:ingredient, company: company, ingredient_category: category, name: "Bond X1", unit: "pieces", active: false)
    old2 = create(:ingredient, company: company, ingredient_category: category, name: "Bond X2", unit: "pieces", active: false)

    get admin_inventory_variant_grouping_index_path
    expect(response.body).to include("Parion A1")
    expect(response.body).not_to include(old1.name)

    get admin_inventory_variant_grouping_index_path(tab: "inactive")
    expect(response.body).to include(old1.name, old2.name)
    expect(response.body).not_to include("Parion A1")

    post admin_inventory_variant_grouping_index_path, params: { tab: "inactive", groups: { "0" => {
      approve: "1", family_name: "Bond", option_name: "Size",
      members: { old1.id => { include: "1", value: "X1" }, old2.id => { include: "1", value: "X2" } }
    } } }
    expect(response).to redirect_to(admin_inventory_variant_grouping_index_path(tab: "inactive"))
  end

  it "reports a group it could not make and leaves its products alone" do
    post admin_inventory_variant_grouping_index_path, params: { groups: { "0" => {
      approve: "1", family_name: "Parion", option_name: "",
      members: { a1.id => { include: "1", value: "A1" }, a2.id => { include: "1", value: "A2" } }
    } } }

    expect(flash[:alert]).to be_present
    expect(ProductFamily.count).to eq(0)
  end

  it "offers the family in the product search and the popup data on line forms" do
    family = ProductFamily.create!(company: company, name: "Parion")
    shade = family.product_options.create!(name: "Shade")
    shade.add_values!(%w[A1 A2])
    [a1, a2].each_with_index do |ing, i|
      Inventory::ProductVariants.assign!(ing, family: family, value_ids_by_option: { shade.id => shade.product_option_values[i].id })
    end

    get new_admin_sales_customer_invoice_path
    expect(response.body).to include("family:#{family.id}", "data-variant-picker-families-value")

    get new_admin_sales_credit_note_path
    expect(response.body).to include("family:#{family.id}")

    get new_admin_inventory_vendor_invoice_path
    expect(response.body).to include("family:#{family.id}")
  end

  it "is not offered to a restaurant" do
    restaurant = create(:company, business_type: "restaurant")
    Current.company = restaurant
    sign_in create(:user, :owner, company: restaurant)

    get admin_inventory_product_families_path
    expect(response).to have_http_status(:redirect)
  end
end
