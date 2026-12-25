# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Admin cheapest free offers", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { create(:company) }
  let(:owner) { create(:user, :owner, company: company) }
  let!(:beef) { create(:category, company: company, name: "Beef") }
  let(:attrs) do
    { name: "3 for 2", set_size: "3", location_id: "", category_ids: ["", beef.id],
      starts_at: 1.hour.ago, ends_at: 2.days.from_now, active: "1" }
  end

  before do
    Current.company = company
    sign_in owner
  end

  it "creates, lists, edits and deletes an offer" do
    get new_admin_cheapest_free_offer_path
    expect(response).to have_http_status(:ok)

    post admin_cheapest_free_offers_path, params: { cheapest_free_offer: attrs }
    offer = CheapestFreeOffer.sole
    expect(offer).to have_attributes(set_size: 3, category_ids: [beef.id], location_id: nil)

    %w[all running off].each do |status|
      get admin_cheapest_free_offers_path(status: status)
      expect(response).to have_http_status(:ok)
      expect(response.body.include?("3 for 2")).to eq(status != "off")
    end

    get edit_admin_cheapest_free_offer_path(offer)
    expect(response).to have_http_status(:ok)
    patch admin_cheapest_free_offer_path(offer), params: { cheapest_free_offer: { set_size: "4" } }
    expect(offer.reload.set_size).to eq(4)

    delete admin_cheapest_free_offer_path(offer)
    expect(CheapestFreeOffer.count).to eq(0)
  end

  it "saves the discount on the cheapest piece and shows it in the list" do
    post admin_cheapest_free_offers_path, params: { cheapest_free_offer: attrs.merge(set_size: "2", discount_percent: "50") }
    expect(CheapestFreeOffer.sole.discount_percent).to eq(50)

    get admin_cheapest_free_offers_path
    expect(response.body).to include(I18n.t("admin.cheapest_free_offers.rule_text_percent", take: 2, percent: 50))
  end

  it "refuses an offer with no category" do
    post admin_cheapest_free_offers_path, params: { cheapest_free_offer: attrs.merge(category_ids: [""]) }
    expect(response).to have_http_status(:unprocessable_entity)
    expect(CheapestFreeOffer.count).to eq(0)
  end

  it "is closed to cashiers" do
    sign_in create(:user, company: company, role: "cashier")
    get admin_cheapest_free_offers_path
    expect(response).not_to have_http_status(:ok)
  end
end
