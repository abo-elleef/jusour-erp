# frozen_string_literal: true

require "rails_helper"

# What customers see of a delivery offer: the picker, the checkout and the order page.
RSpec.describe "Delivery offers shown to customers", type: :request do
  let(:item) { create(:menu_item, company: company, name: "Koshary", base_price_cents: 5_000) }

  describe "restaurant menu" do
    let(:company) { create(:company) }
    let(:branch) { online_branch(company) }

    before do
      Current.company = company
      create(:location_menu_item, location: branch, menu_item: item, available: true)
      branch.delivery_areas.create!(company: company, name: "Dokki", fee_cents: 2_000, position: 1)
      branch.delivery_areas.create!(company: company, name: "Maadi", fee_cents: 3_000, position: 2,
                                    discount_type: "percentage", discount_value: 50)
    end

    it "lists the area on offer first, with its price, old price and badge" do
      get public_menu_path(company_slug: company.slug, location_slug: branch.slug)
      expect(response).to have_http_status(:ok)
      options = JSON.parse(Nokogiri::HTML(response.body).at("[data-searchable-select-options]")["data-searchable-select-options"])
      expect(options.map { |o| o["value"] }.size).to eq(2)
      expect(options.first).to include("label" => a_string_matching(/Maadi.*15\.00/), "fee_before" => a_string_matching(/30\.00/),
                                       "badge" => a_string_including("50%"))
      expect(options.last).to include("badge" => nil, "fee_before" => nil)
    end

    it "shows the discount on the customer's order page" do
      area = branch.delivery_areas.find_by!(name: "Maadi")
      request = OnlineOrders::SubmitService.call(location: branch, params: online_params(item: item, area: area), ip: "1.1.1.1").request
      get public_online_order_path(company_slug: company.slug, token: request.token)
      expect(response.body).to include("30.00", "15.00").and match(/Delivery discount|خصم التوصيل/)
    end
  end

  describe "distribution website" do
    include_context "storefront orders setup"

    before { area.update!(discount_type: "fixed_amount", discount_value: 20) }

    it "shows the offer in the area list and the old fee in the basket total" do
      get public_storefront_basket_path(company_slug: company.slug)
      expect(response).to have_http_status(:ok)
      expect(Nokogiri::HTML(response.body).at("option[value='#{area.id}']").text).to include("30.00", "20")

      post public_storefront_basket_quote_path(company_slug: company.slug), as: :json,
           params: { items: [{ listing_id: mirror.id, quantity: 1 }], location_id: branch.id,
                     fulfillment: "delivery", delivery_area_id: area.id }
      expect(response.parsed_body).to include("delivery_fee" => a_string_including("30.00"),
                                              "delivery_fee_before" => a_string_including("50.00"), "total_cents" => 7_500)
    end
  end
end
