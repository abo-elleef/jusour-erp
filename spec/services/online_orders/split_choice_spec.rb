# frozen_string_literal: true

require "rails_helper"

# Split groups on online orders: the customer (or the call center) spreads a
# meal's pieces across hot and cold, the request keeps the counts, its pages
# read "Hot ×4", and accepting it builds an order line with the same counts.
RSpec.describe "Online orders with split choices" do
  include ActiveJob::TestHelper

  let(:company) { create(:company) }
  let(:branch) { online_branch(company) }
  let(:cashier) { create(:user, company: company, role: "cashier") }
  let(:meal) { create(:menu_item, company: company, name: "Family 12", base_price_cents: 30_000) }
  let(:spice) { ModifierGroup.create!(company: company, name: "Hot or cold", required: true, split: true) }
  let(:hot) { spice.modifiers.create!(company: company, name: "Hot", position: 0) }
  let(:cold) { spice.modifiers.create!(company: company, name: "Cold", position: 1) }

  before do
    Current.company = company
    create(:location_menu_item, location: branch, menu_item: meal, available: true)
    [hot, cold]
    meal.menu_item_modifier_groups.create!(modifier_group: spice, position: 0, split_count: 12)
  end

  def submit(split)
    line = { "menu_item_id" => meal.id, "quantity" => 1, "modifier_ids" => split.keys, "split_quantities" => split }
    OnlineOrders::SubmitService.call(location: branch, params: online_params(item: meal, items: [line]))
  end

  it "tells the ordering popup each meal's piece count" do
    json = JSON.parse(ApplicationController.helpers.orderable_item_json(meal.reload, branch))
    expect(json["groups"].sole).to include("id" => spice.id, "split" => 12)
  end

  it "keeps the counts on the request and shows them on its pages" do
    request = submit(hot.id => "4", cold.id => "8").request

    expect(request.cart.sole["split_quantities"]).to eq(hot.id => 4, cold.id => 8)
    modifiers = request.quote["lines"].sole["modifiers"]
    expect(modifiers.to_h { |m| [m["name"], m["quantity"]] }).to eq("Hot" => 4, "Cold" => 8)
    expect(ApplicationController.helpers.snapshot_modifier_labels(modifiers)).to eq(["Hot ×4", "Cold ×8"])
  end

  it "refuses a split that doesn't add up" do
    result = submit(hot.id => "4", cold.id => "4")
    expect(result).not_to be_ok
    expect(result.error).to eq(:bad_items)
  end

  it "builds the order line with the same counts on accept" do
    request = submit(hot.id => "4", cold.id => "8").request
    order = OnlineOrders::AcceptService.call(request: request, user: cashier).order

    choices = order.order_items.sole.order_item_modifiers
    expect(choices.to_h { |m| [m.name, m.quantity] }).to eq("Hot" => 4, "Cold" => 8)
  end
end
