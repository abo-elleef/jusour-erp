# frozen_string_literal: true

require "rails_helper"

# A split group on the register: the popup shows a count per option, the line
# keeps those counts, and the cart, the order page and the kitchen ticket show
# them ("Hot ×4", "Cold ×8").
RSpec.describe "POS split choice", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { create(:company) }
  let!(:branch) { create(:location, company: company, name: "Main Branch") }
  let(:cashier) { create(:user, company: company, role: "cashier") }
  let(:meal) { create(:menu_item, company: company, name: "Family 12", base_price_cents: 30_000) }
  let(:spice) { ModifierGroup.create!(company: company, name: "Hot or cold", required: true, split: true) }
  let!(:hot) { spice.modifiers.create!(company: company, name: "Hot", position: 0) }
  let!(:cold) { spice.modifiers.create!(company: company, name: "Cold", position: 1) }

  before do
    Current.company = company
    create(:location_menu_item, location: branch, menu_item: meal, available: true)
    meal.menu_item_modifier_groups.create!(modifier_group: spice, position: 0, split_count: 12)
    sign_in cashier
    open_drawer_for(cashier, location: branch)
    get pos_path
  end

  def add(counts, quantity: 1)
    post pos_order_items_path, params: { menu_item_id: meal.id, quantity: quantity, split_quantities: counts },
      headers: { "Accept" => "text/vnd.turbo-stream.html" }
  end

  def line
    OrderItem.where(menu_item: meal).sole
  end

  it "shows a count per option with quick buttons instead of radio buttons" do
    get pos_modifier_form_path(menu_item_id: meal.id)
    doc = Nokogiri::HTML(response.body)
    group = doc.at("[data-split-choice-target='group']")

    expect(group["data-split-total"]).to eq("12")
    expect(group.css("input[data-split-count]").map { |i| i["name"] })
      .to eq(["split_quantities[#{hot.id}]", "split_quantities[#{cold.id}]"])
    expect(group.css("input[type=radio]")).to be_empty
    expect(group.text).to include(I18n.t("pos.modifier.split_half"))
  end

  it "keeps each option's count on the line" do
    add({ hot.id => "4", cold.id => "8" })

    expect(line.order_item_modifiers.to_h { |m| [m.name, m.quantity] }).to eq("Hot" => 4, "Cold" => 8)
    expect(line.modifier_labels).to eq(["Hot ×4", "Cold ×8"])
  end

  it "accepts Arabic-Indic digits" do
    add({ hot.id => "٣", cold.id => "٩" })
    expect(line.order_item_modifiers.to_h { |m| [m.name, m.quantity] }).to eq("Hot" => 3, "Cold" => 9)
  end

  it "leaves an option with zero pieces off the line" do
    add({ hot.id => "12", cold.id => "0" })
    expect(line.order_item_modifiers.map(&:name)).to eq(["Hot"])
    expect(line.order_item_modifiers.sole.quantity).to eq(12)
  end

  it "refuses a split that doesn't add up, with a message naming the group" do
    add({ hot.id => "4", cold.id => "4" })

    expect(response).to have_http_status(:unprocessable_entity)
    expect(response.body).to include(I18n.t("pos.modifier.split_mismatch", group: spice.name))
    expect(OrderItem.where(menu_item: meal)).to be_empty
  end

  it "gives every piece to a single option sent the old way (one pick, no count)" do
    post pos_order_items_path, params: { menu_item_id: meal.id, modifier_group_selections: { spice.id => cold.id } },
      headers: { "Accept" => "text/vnd.turbo-stream.html" }
    expect(line.order_item_modifiers.sole.quantity).to eq(12)
  end

  it "merges the same split into one line, but not a different split" do
    add({ hot.id => "4", cold.id => "8" })
    add({ hot.id => "4", cold.id => "8" })
    expect(line.quantity).to eq(2)

    add({ hot.id => "6", cold.id => "6" })
    expect(OrderItem.where(menu_item: meal).count).to eq(2)
  end

  it "shows the counts in the cart and on the kitchen ticket" do
    add({ hot.id => "4", cold.id => "8" })
    get pos_path
    expect(response.body).to include("Hot ×4", "Cold ×8")

    detail = Printing::Escpos::TicketItemsTable.detail_lines(line, limit: 60).join(" ")
    expect(detail).to include("Hot ×4", "Cold ×8")
  end
end
