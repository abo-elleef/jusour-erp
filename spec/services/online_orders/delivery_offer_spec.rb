# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Self-order delivery offers" do
  let(:company) { create(:company) }
  let!(:branch) { Current.company = company; online_branch(company) }
  let(:cashier) { create(:user, company: company, role: "cashier") }
  let(:item) { create(:menu_item, company: company, base_price_cents: 10_000) }
  let!(:area) do
    DeliveryArea.create!(company: company, location: branch, name: "Maadi", fee_cents: 3_000,
                         discount_type: "percentage", discount_value: 50)
  end

  before { create(:location_menu_item, location: branch, menu_item: item, available: true) }

  it "charges the offer, and the accepted order keeps it after the offer ends" do
    result = OnlineOrders::SubmitService.call(location: branch, params: online_params(item: item, area: area), ip: "1.1.1.1")
    expect(result.error).to be_nil
    request = result.request
    expect(request).to have_attributes(delivery_fee_cents: 1_500, delivery_fee_discount_cents: 1_500, total_cents: 21_500)

    area.update!(discount_type: "")
    accepted = OnlineOrders::AcceptService.call(request: request, user: cashier)
    expect(accepted.error).to be_nil
    expect(accepted.order.reload).to have_attributes(delivery_fee_cents: 1_500, delivery_fee_discount_cents: 1_500, total_cents: 21_500)
  end
end
