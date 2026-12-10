# frozen_string_literal: true

require "rails_helper"

# Product families on the website: one card per family while browsing, chips
# between versions on a product page, and bundles whose "any version" items
# the visitor picks (the picks ride in the basket key).
RSpec.describe "Storefront product families", type: :request do
  include_context "storefront orders setup"

  let(:slug) { company.slug }
  let(:family) { ProductFamily.create!(company: company, name: "Parion", ingredient_category: category) }
  let(:shade) { family.product_options.create!(name: "Shade") }
  let(:values) { shade.add_values!(%w[A1 A2]).index_by(&:name) }
  let!(:a1) { listed_variant("A1") }
  let!(:a2) { listed_variant("A2") }
  # 2 × any Parion + 1 mirror for 200.
  let!(:bundle) do
    Bundle.create!(name: "Shade kit", price_cents: 20_000, storefront_published: true, bundle_items_attributes: [
      { target: "#{ProductFamily::OPTION_PREFIX}#{family.id}", quantity: 2 }, { target: mirror.ingredient_id, quantity: 1 }
    ])
  end

  def listed_variant(name)
    item = create(:ingredient, company: company, ingredient_category: category, name: "Parion #{name}", selling_price_cents: 8_500)
    Inventory::ProductVariants.assign!(item, family: family, value_ids_by_option: { shade.id => values[name].id })
    StorefrontListing.create!(company: company, ingredient: item)
  end

  def quote(items)
    post public_storefront_basket_quote_path(company_slug: slug), as: :json,
         params: { items: items, location_id: branch.id, fulfillment: "pickup" }
    response.parsed_body
  end

  it "shows one card per family while browsing, and each version when searching" do
    get public_storefront_home_path(company_slug: slug, category: category.id)
    expect(response.body).to include(public_storefront_product_path(company_slug: slug, listing_slug: a1.slug))
    expect(response.body).not_to include(public_storefront_product_path(company_slug: slug, listing_slug: a2.slug))
    expect(response.body).to include(I18n.t("public.storefront.options_count", count: 2, locale: :en))

    get public_storefront_home_path(company_slug: slug, q: "Parion A2")
    expect(response.body).to include(public_storefront_product_path(company_slug: slug, listing_slug: a2.slug))
  end

  it "links the versions to each other on a product page" do
    get public_storefront_product_path(company_slug: slug, listing_slug: a1.slug)
    expect(response.body).to include("Shade", public_storefront_product_path(company_slug: slug, listing_slug: a2.slug))
    expect(response.body).to include(bundle.name)
  end

  it "asks the visitor to pick versions on the bundle page" do
    get public_storefront_bundle_path(company_slug: slug, bundle_slug: bundle.slug)
    expect(response.body).to include("storefront-bundle-picks", a1.ingredient_id, a2.ingredient_id)
  end

  it "prices only complete picks and carries them to the invoice" do
    full = Bundle.basket_key_with_picks(bundle.id, { a1.ingredient_id => 1, a2.ingredient_id => 1 })
    short = Bundle.basket_key_with_picks(bundle.id, { a1.ingredient_id => 1 })

    body = quote([{ listing_id: full, quantity: 2 }, { listing_id: short, quantity: 1 }, { listing_id: bundle.basket_key, quantity: 1 }])
    expect(body["unavailable"]).to contain_exactly(short, bundle.basket_key)

    Current.company = company # the request above reset it
    request = StorefrontOrders::SubmitService.call(
      storefront: storefront, params: order_params(items: [{ listing_id: full, quantity: 2 }])
    ).request
    expect(request.total_cents).to eq(40_000)

    invoice = StorefrontOrders::ConvertService.call(request: request, user: owner).invoice
    lines = invoice.customer_invoice_bundles.sole.customer_invoice_lines
    expect(lines.map { |l| [l.ingredient.name, l.quantity.to_i] })
      .to contain_exactly(["Mouth mirror", 2], ["Parion A1", 2], ["Parion A2", 2])
    expect(lines.sum(&:line_total_cents)).to eq(40_000)
  end
end
