# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Public storefront orders", type: :request do
  include_context "storefront orders setup"

  let(:slug) { company.slug }

  it "shows add-to-basket buttons and the basket link only while orders are on" do
    get public_storefront_product_path(company_slug: slug, listing_slug: mirror.slug)
    expect(response.body).to include("storefront-basket#add", public_storefront_basket_path(company_slug: slug))

    storefront.update!(orders_enabled: false)
    get public_storefront_product_path(company_slug: slug, listing_slug: mirror.slug)
    expect(response.body).not_to include("storefront-basket#add")
    expect(response.body).not_to include(public_storefront_basket_path(company_slug: slug))
  end

  it "renders the basket page with branches, areas and payment methods" do
    get public_storefront_basket_path(company_slug: slug)

    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Nasr City", "Heliopolis", "InstaPay", "Send to acme@instapay")
  end

  it "hides buying and the basket until a location takes website orders" do
    branch.update!(storefront_orders_enabled: false)

    get public_storefront_product_path(company_slug: slug, listing_slug: mirror.slug)
    expect(response.body).not_to include("storefront-basket#add")

    get public_storefront_basket_path(company_slug: slug)
    expect(response).to have_http_status(:not_found)
  end

  it "offers a warehouse that takes website orders, with its delivery areas" do
    warehouse = create(:location, company: company, name: "Main warehouse", location_type: "central_kitchen",
                                  storefront_orders_enabled: true)
    DeliveryArea.create!(company: company, location: warehouse, name: "Giza", fee_cents: 7_000, shipping_company: courier)

    get public_storefront_basket_path(company_slug: slug)
    expect(response.body).to include("Main warehouse", "Giza")
  end

  it "is not found while the storefront takes no orders" do
    storefront.update!(orders_enabled: false)
    get public_storefront_basket_path(company_slug: slug)
    expect(response).to have_http_status(:not_found)
  end

  it "prices the basket, ignoring prices the browser sends" do
    post public_storefront_basket_quote_path(company_slug: slug), as: :json,
         params: { items: [{ listing_id: mirror.id, quantity: 3, unit_price_cents: 1 }],
                   location_id: branch.id, fulfillment: "delivery", delivery_area_id: area.id }

    body = response.parsed_body
    expect(body["total_cents"]).to eq(18_500)
    expect(body["lines"].first).to include("name" => "Mouth mirror", "quantity" => 3)
    expect(body["unavailable"]).to eq([])
  end

  it "sends the order and opens its tracking page" do
    post public_storefront_orders_path(company_slug: slug),
         params: order_params(payment_choice: "method", sales_payment_method_id: instapay.id, payment_proof_image: proof_upload)

    expect(response).to have_http_status(:created)
    request_record = StorefrontOrderRequest.last
    expect(response.parsed_body["url"]).to eq(public_storefront_order_path(company_slug: slug, token: request_record.token))

    get response.parsed_body["url"]
    expect(response.body).to include("Order received", "Mouth mirror", "InstaPay")
  end

  it "explains a refused order" do
    post public_storefront_orders_path(company_slug: slug), params: order_params(phone: "12")

    expect(response).to have_http_status(:unprocessable_content)
    expect(response.parsed_body["message"]).to eq("Please enter a valid Egyptian mobile number.")
  end

  it "works on the storefront's own subdomain" do
    host! "acme.#{Storefront.base_domain}"
    get storefront_host_basket_path
    expect(response).to have_http_status(:ok)
    expect(response.body).to include(storefront_host_orders_path)
  end
end
