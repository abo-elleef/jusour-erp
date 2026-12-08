# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Storefront bundles", type: :request do
  include_context "storefront orders setup"

  let(:slug) { company.slug }

  # Mirror 45 + gloves 99 at list = 189 for 2 mirrors and 1 box; sold at 150.
  let!(:bundle) do
    Bundle.create!(name: "Starter kit", price_cents: 15_000, storefront_published: true,
                   bundle_items_attributes: [{ ingredient_id: mirror.ingredient_id, quantity: 2 },
                                             { ingredient_id: gloves.ingredient_id, quantity: 1 }])
  end

  def add_section(type, position, **settings)
    StorefrontSection.new(storefront: storefront, section_type: type, position: position).tap do |s|
      s.assign_settings(settings)
      s.save!
    end
  end

  def quote(items)
    post public_storefront_basket_quote_path(company_slug: slug), as: :json,
         params: { items: items, location_id: branch.id, fulfillment: "pickup" }
    response.parsed_body
  end

  describe "pages" do
    it "shows the bundle page with its products, saving and an add button" do
      get public_storefront_bundle_path(company_slug: slug, bundle_slug: bundle.slug)

      expect(response).to have_http_status(:ok)
      body = response.body
      expect(body).to include("Starter kit", "Mouth mirror", "Nitrile gloves", bundle.basket_key)
      expect(body).to include(I18n.t("public.storefront.bundles.whole_only", locale: :en))
      expect(body).to include("39") # saving 189 - 150
    end

    it "is not found while unpublished, inactive, out of its dates, or when prices are hidden" do
      [
        -> { bundle.update!(storefront_published: false) },
        -> { bundle.update!(active: false) },
        -> { bundle.update!(ends_on: Date.yesterday, starts_on: nil) },
        -> { storefront.update!(show_prices: false) }
      ].each do |change|
        bundle.update!(storefront_published: true, active: true, starts_on: nil, ends_on: nil)
        storefront.update!(show_prices: true)
        change.call

        get public_storefront_bundle_path(company_slug: slug, bundle_slug: bundle.slug)
        expect(response).to have_http_status(:not_found)
      end
    end

    it "never shows another company's bundle" do
      other = create(:company, business_type: "distribution", slug: "other-co")
      Current.company = other
      item = create(:ingredient, company: other, ingredient_category: create(:ingredient_category, company: other))
      item2 = create(:ingredient, company: other, ingredient_category: item.ingredient_category)
      foreign = Bundle.create!(name: "Foreign", price_cents: 100, storefront_published: true,
                               bundle_items_attributes: [{ ingredient_id: item.id, quantity: 1 }, { ingredient_id: item2.id, quantity: 1 }])
      Current.company = company

      get public_storefront_bundle_path(company_slug: slug, bundle_slug: foreign.slug)
      expect(response).to have_http_status(:not_found)
    end

    it "shows a bundles block on the home page" do
      add_section("bundles", 0, title: "Clinic bundles")

      get public_storefront_home_path(company_slug: slug)

      expect(response.body).to include("Clinic bundles", "Starter kit",
                                       public_storefront_bundle_path(company_slug: slug, bundle_slug: bundle.slug))
    end

    it "offers the bundle on its products' pages" do
      get public_storefront_product_path(company_slug: slug, listing_slug: mirror.slug)

      expect(response.body).to include(I18n.t("public.storefront.bundles.save_with", locale: :en), "Starter kit")
    end

    it "lists the bundle in the sitemap" do
      get public_storefront_sitemap_path(company_slug: slug)

      expect(response.body).to include("/bundles/#{bundle.slug}")
    end
  end

  describe "basket" do
    it "prices a bundle at the bundle price, from the server" do
      body = quote([{ listing_id: bundle.basket_key, quantity: 2, unit_price_cents: 1 }])

      expect(body["unavailable"]).to eq([])
      expect(body["total_cents"]).to eq(30_000)
      expect(body["lines"].first).to include("bundle_id" => bundle.id, "name" => "Starter kit", "quantity" => 2,
                                             "unit_price_cents" => 15_000)
      expect(body["lines"].first["items"]).to eq([{ "name" => "Mouth mirror", "quantity" => 2 },
                                                  { "name" => "Nitrile gloves", "quantity" => 1 }])
    end

    it "mixes bundles and loose products in one basket" do
      body = quote([{ listing_id: bundle.basket_key, quantity: 1 }, { listing_id: mirror.id, quantity: 1 }])

      expect(body["total_cents"]).to eq(15_000 + 4_500)
    end

    it "flags an unknown or unpublished bundle as unavailable" do
      bundle.update!(storefront_published: false)
      body = quote([{ listing_id: bundle.basket_key, quantity: 1 }, { listing_id: "bundle:not-a-uuid", quantity: 1 }])

      expect(body["unavailable"]).to contain_exactly(bundle.basket_key, "bundle:not-a-uuid")
    end
  end

  describe "web order" do
    it "becomes a draft invoice with the bundle at the quoted price, even after the bundle price changes" do
      request = StorefrontOrders::SubmitService.call(
        storefront: storefront, params: order_params(items: [{ listing_id: bundle.basket_key, quantity: 1 },
                                                             { listing_id: gloves.id, quantity: 1 }])
      ).request
      expect(request.total_cents).to eq(15_000 + 9_900)

      get public_storefront_order_path(company_slug: slug, token: request.token)
      expect(response.body).to include("<li><bdi><span class=\"tabular-nums\">2</span> × Mouth mirror</bdi></li>",
                                       "<li><bdi><span class=\"tabular-nums\">1</span> × Nitrile gloves</bdi></li>")

      Current.company = company # the request above reset it
      bundle.update!(price_cents: 20_000)
      invoice = StorefrontOrders::ConvertService.call(request: request, user: owner).invoice

      expect(invoice.total_cents).to eq(24_900)
      invoice_bundle = invoice.customer_invoice_bundles.sole
      expect(invoice_bundle).to have_attributes(bundle: bundle, quantity: 1, unit_price_cents: 15_000)
      bundled = invoice_bundle.customer_invoice_lines.sort_by { |l| l.ingredient.name }
      expect(bundled.map { |l| [l.ingredient.name, l.quantity.to_i] }).to eq([["Mouth mirror", 2], ["Nitrile gloves", 1]])
      expect(bundled.sum(&:line_total_cents)).to eq(15_000)
      expect(invoice.customer_invoice_lines.unbundled.map { |l| [l.ingredient.name, l.line_total_cents] })
        .to eq([["Nitrile gloves", 9_900]])
    end
  end
end
