# frozen_string_literal: true

require "rails_helper"

# The admin order page shows a delivery order's area (linked to the area's edit
# page), or a dash when none was picked.
RSpec.describe "Admin order page delivery area", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { create(:company) }
  let!(:branch) { create(:location, company: company, name: "Main Branch") }
  let(:manager) { create(:user, :manager, company: company) }
  let(:area) { DeliveryArea.create!(company: company, location: branch, name: "Dokki", name_ar: "الدقي", fee_cents: 3_500) }

  before do
    Current.company = company
    sign_in manager
  end

  def delivery_order(**attrs)
    Current.company = company
    order = create(:order, user: manager, company: company, location: branch, status: "submitted",
                           order_type: "delivery", delivery_address: "12 Nile St", **attrs)
    create(:order_item, order: order)
    order.recalculate_totals!
    order
  end

  it "shows the area, linked to its edit page" do
    order = delivery_order(delivery_area: area)
    get admin_order_path(order)

    row = Nokogiri::HTML(response.body).at('[data-testid="order-delivery-area"]')
    link = row.at("a")
    expect(link.text.strip).to eq(area.display_name)
    expect(link["href"]).to eq(edit_admin_location_delivery_area_path(branch, area))
  end

  it "shows a dash when no area was picked" do
    order = delivery_order
    get admin_order_path(order)

    row = Nokogiri::HTML(response.body).at('[data-testid="order-delivery-area"]')
    expect(row.at("a")).to be_nil
    expect(row.text).to include("—")
  end

  it "shows no area row on a takeaway order" do
    Current.company = company
    order = create(:order, user: manager, company: company, location: branch, status: "submitted", order_type: "pickup")
    get admin_order_path(order)

    expect(response.body).not_to include("order-delivery-area")
  end
end
