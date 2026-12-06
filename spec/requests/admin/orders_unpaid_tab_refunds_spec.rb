# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Admin orders quick filters with refunds", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { create(:company) }
  let!(:branch) { create(:location, company: company) }
  let(:manager) { create(:user, :manager, company: company) }

  before do
    Current.company = company
    sign_in manager
  end

  def completed_order(total:, refunded: 0)
    order = create(:order, user: manager, company: company, location: branch, status: "completed")
    create(:order_item, order: order, unit_price_cents: total)
    order.recalculate_totals!
    status = refunded.zero? ? "completed" : (refunded >= order.total_cents ? "refunded" : "partially_refunded")
    create(:payment, order: order, amount_cents: order.total_cents, status: status,
                     payment_method: "cash", refunded_amount_cents: refunded)
    order
  end

  it "does not count a refunded order as unpaid" do
    completed_order(total: 10_000)
    completed_order(total: 4_000, refunded: 4_000)

    get admin_orders_path

    expect(response).to have_http_status(:ok)
    page = Nokogiri::HTML(response.body)
    unpaid_tab = page.css("a").find { |a| a["href"].to_s.include?("focus=unpaid") }
    expect(unpaid_tab.at_css("span").text.strip).to eq("0")
  end
end
