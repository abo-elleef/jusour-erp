# frozen_string_literal: true

require "rails_helper"

# The public checkout endpoints carry a split line's counts: the preview
# prices it, and the order sent (multipart, the way the page posts it) keeps
# them. A filter that dropped split_quantities once made every split line
# "pieces incomplete" here while the service itself was fine.
RSpec.describe "Public ordering with split choices", type: :request do
  let(:company) { create(:company) }
  let(:branch) { online_branch(company) }
  let(:meal) { create(:menu_item, company: company, name: "Family 12", base_price_cents: 30_000) }
  let(:spice) { ModifierGroup.create!(company: company, name: "Hot or cold", required: true, split: true) }
  let(:hot) { spice.modifiers.create!(company: company, name: "Hot", position: 0) }
  let(:cold) { spice.modifiers.create!(company: company, name: "Cold", position: 1) }
  let(:line) do
    { menu_item_id: meal.id, quantity: 1, modifier_ids: [hot.id, cold.id], split_quantities: { hot.id => 4, cold.id => 8 } }
  end

  before do
    Current.company = company
    create(:location_menu_item, location: branch, menu_item: meal, available: true)
    [hot, cold]
    meal.menu_item_modifier_groups.create!(modifier_group: spice, position: 0, split_count: 12)
  end

  it "prices a split line in the checkout preview" do
    post public_online_order_quote_path(company_slug: company.slug, location_slug: branch.slug),
      params: { items: [line], fulfillment: "pickup" }, as: :json

    expect(response.parsed_body["errors"]).to be_blank
    expect(response.parsed_body["subtotal"]).to include("300")
  end

  it "keeps the counts on the order sent from the page" do
    body = online_params(item: meal, items: [line])
    post public_online_orders_path(company_slug: company.slug, location_slug: branch.slug), params: { order: body.to_json }

    expect(OnlineOrderRequest.sole.cart.sole["split_quantities"]).to eq(hot.id => 4, cold.id => 8)
  end
end
