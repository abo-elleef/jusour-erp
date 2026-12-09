# frozen_string_literal: true

require "rails_helper"

# Menu > Upsell: when the cashier places or charges a draft, the register offers
# extras the order usually has (pos_upsell_controller.js decides in the browser).
# The server side: the rules and cart state the page carries, and the one request
# that adds what was ticked and records what was shown.
RSpec.describe "POS upsell", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { create(:company) }
  let!(:branch) { create(:location, company: company) }
  let(:cashier) { create(:user, company: company, role: "cashier") }
  let(:chicken) { create(:category, company: company, name: "Chicken") }
  let(:drinks) { create(:category, company: company, name: "Drinks") }
  let(:meal) { create(:menu_item, company: company, category: chicken, name: "Chicken meal", base_price_cents: 15_000) }
  let(:cola) { create(:menu_item, company: company, category: drinks, name: "Cola", base_price_cents: 2_000) }
  let(:size) { ModifierGroup.create!(company: company, name: "Size", required: true) }
  let(:medium) { size.modifiers.create!(name: "Medium", price_adjustment_cents: 500) }
  let(:rule) do
    cola.menu_item_modifier_groups.create!(modifier_group: size, position: 1)
    UpsellRule.create!(company: company, menu_item: cola.reload, modifier: medium,
                       trigger_menu_item_ids: [meal.id], skip_menu_item_ids: [cola.id])
  end

  before do
    Current.company = company
    [meal, cola].each { |item| LocationMenuItem.create!(location: branch, menu_item: item, available: true) }
    rule
    sign_in cashier
    open_drawer_for(cashier, location: branch)
  end

  def start_cart!
    post pos_order_items_path, params: { menu_item_id: meal.id }
    Current.company = company
    Order.find(session[:current_order_id])
  end

  def cart_state
    JSON.parse(Nokogiri::HTML(response.body).at("#pos-upsell-cart").text)
  end

  def upsell!(order, shown:, accepted: [], headers: {})
    post pos_upsell_path, params: { order_id: order.id, shown: shown, accepted: accepted }.to_json,
                          headers: { "CONTENT_TYPE" => "application/json", "ACCEPT" => "text/vnd.turbo-stream.html",
                                     "X-Pos-Cart" => order.id }.merge(headers)
    Current.company = company
  end

  it "gives the register the rules, priced at the branch with the choice" do
    get pos_path

    rules = JSON.parse(Nokogiri::HTML(response.body).at("#pos-upsell-dialog script[type='application/json']").text)
    expect(rules).to contain_exactly(a_hash_including(
      "id" => rule.id, "menu_item_id" => cola.id, "modifier_id" => medium.id, "label" => "Cola – Medium",
      "price_cents" => 2_500, "trigger_menu_item_ids" => [meal.id], "skip_menu_item_ids" => [cola.id]
    ))
  end

  it "leaves out a rule whose item is off at this branch" do
    LocationMenuItem.find_by(menu_item: cola).update!(available: false)
    get pos_path

    expect(JSON.parse(Nokogiri::HTML(response.body).at("#pos-upsell-dialog script[type='application/json']").text)).to eq([])
  end

  it "follows the upsell settings: limit and buttons, or no rules when the POS is off" do
    UpsellSettings.current.update(upsell_max_shown: "2", upsell_pos_trigger: "charge")
    get pos_path
    dialog = Nokogiri::HTML(response.body).at("#pos-upsell-dialog")
    expect(dialog["data-pos-upsell-max-value"]).to eq("2")
    expect(JSON.parse(dialog["data-pos-upsell-shortcuts-value"])).to eq(["charge"])

    Current.company = company
    expect(UpsellSettings.current.update(upsell_pos_enabled: "0")).to be(true)
    get pos_path
    expect(JSON.parse(Nokogiri::HTML(response.body).at("#pos-upsell-dialog script[type='application/json']").text)).to eq([])
  end

  it "tells the register a fresh draft can still be offered, with its items" do
    order = start_cart!
    get pos_path

    expect(cart_state).to include("order_id" => order.id, "offerable" => true,
                                  "lines" => [{ "menu_item_id" => meal.id }])
  end

  it "adds the ticked suggestion with its choice, records it, and offers once" do
    order = start_cart!

    expect { upsell!(order, shown: [rule.id], accepted: [rule.id]) }
      .to change { order.order_items.count }.by(1)

    expect(response.media_type).to eq("text/vnd.turbo-stream.html")
    line = order.order_items.find_by(menu_item: cola)
    expect(line.order_item_modifiers.map(&:modifier_id)).to eq([medium.id])
    event = order.upsell_events.sole
    expect(event).to have_attributes(upsell_rule_id: rule.id, user_id: cashier.id, location_id: branch.id, price_cents: 2_500)
    expect(event.accepted_at).to be_present
    expect(order.reload.upsell_offered_at).to be_present
    expect(order.total_cents).to be > 15_000

    get pos_path
    expect(cart_state["offerable"]).to be(false)
  end

  it "only records when nothing was ticked" do
    order = start_cart!

    expect { upsell!(order, shown: [rule.id]) }.not_to(change { order.order_items.count })

    expect(response).to have_http_status(:no_content)
    expect(order.upsell_events.sole.accepted_at).to be_nil
    expect(order.reload.upsell_offered_at).to be_present
  end

  it "adds nothing to an order that was placed meanwhile, but still records" do
    order = start_cart!
    order.update_columns(status: "submitted", placed_at: Time.current)

    expect { upsell!(order, shown: [rule.id], accepted: [rule.id]) }.not_to(change { order.order_items.count })
    expect(response).to have_http_status(:unprocessable_entity)

    upsell!(order, shown: [rule.id])
    expect(order.upsell_events.sole.accepted_at).to be_nil
  end

  it "ignores rule ids from another company" do
    order = start_cart!
    other = create(:company)
    Current.company = other
    foreign = UpsellRule.create!(company: other, menu_item: create(:menu_item, company: other))
    Current.company = company

    upsell!(order, shown: [foreign.id], accepted: [foreign.id])

    expect(order.upsell_events).to be_empty
    expect(order.order_items.count).to eq(1)
  end
end
