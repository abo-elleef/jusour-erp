# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Admin::Accounting upsell report", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { create(:company) }
  let(:owner) { create(:user, :owner, company: company, wages_account_code: 2501) }
  let(:cashier) { create(:user, company: company, name: "Mona", wages_account_code: 2502) }
  let!(:branch) { create(:location, company: company, name: "Main Branch") }
  let(:category) { create(:category, company: company) }
  let(:fries) { create(:menu_item, company: company, category: category, name: "Fries") }
  let(:cola) { create(:menu_item, company: company, category: category, name: "Cola") }
  let(:range) { { start_date: Date.current, end_date: Date.current } }

  before do
    Current.company = company
    sign_in owner
  end

  def order(status: "completed", by: owner, source: "pos")
    create(:order, user: by, company: company, location: branch, status: status, order_type: "pickup", source: source,
                   subtotal_cents: 10_000, total_cents: 10_000, created_at: Time.zone.now.change(hour: 12))
  end

  def shown(order, item, by: owner, added_price: nil)
    UpsellEvent.create!(company: company, order: order, menu_item: item, user: by, location: branch,
                        accepted_at: (Time.current if added_price), price_cents: added_price || 0)
  end

  def rows
    Nokogiri::HTML(response.body).css("[data-testid=upsell-report-row]").map { |tr| tr.css("td").map { |td| td.text.squish } }
  end

  it "counts shown, added, rate and added sales per suggestion, leaving out voided and draft orders" do
    first = order
    shown(first, fries, added_price: 4_500)
    shown(first, cola)
    second = order
    shown(second, fries)
    order # an order with no popup
    shown(order(status: "cancelled"), fries, added_price: 4_500)
    shown(order(status: "draft"), cola, added_price: 2_000)

    get admin_accounting_upsell_reports_path(range)

    expect(response).to have_http_status(:ok)
    expect(rows.map(&:first)).to eq(%w[Fries Cola]) # most added sales first
    expect(rows.first.values_at(1, 2)).to eq(%w[2 1])
    expect(rows.first[3]).to include("50.0%")
    expect(rows.first[4]).to include("45")
    offered = Nokogiri::HTML(response.body).at("[data-testid=upsell-report-offered]").text
    expect(offered).to include("2", "3") # popup on 2 of the 3 counted orders
  end

  it "groups by cashier, and exports CSV" do
    mine = order
    shown(mine, fries, added_price: 4_500)
    theirs = order(by: cashier)
    shown(theirs, cola, by: cashier)

    get admin_accounting_upsell_reports_path(range.merge(group: "cashier"))
    expect(rows.map(&:first)).to contain_exactly(owner.name, "Mona")

    get admin_accounting_upsell_reports_path(range.merge(group: "cashier", format: :csv))
    expect(response.media_type).to eq("text/csv")
    expect(response.body).to include("Mona")
  end

  it "filters by channel, and shows the customer for online popups" do
    shown(order, fries, added_price: 4_500)
    shown(order(source: "online"), cola, by: nil, added_price: 2_000)

    get admin_accounting_upsell_reports_path(range.merge(channel: "online"))
    expect(rows.map(&:first)).to eq(["Cola"])

    get admin_accounting_upsell_reports_path(range.merge(channel: "online", group: "cashier"))
    expect(rows.first.first).to eq(I18n.t("accounting.upsell_reports.customer", locale: :ar))

    get admin_accounting_upsell_reports_path(range.merge(channel: "pos"))
    expect(rows.map(&:first)).to eq(["Fries"])
  end
end
