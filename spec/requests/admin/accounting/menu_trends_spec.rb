# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Admin::Accounting menu trends", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { create(:company) }
  let(:owner) { create(:user, :owner, company: company, wages_account_code: 2501) }
  let!(:branch) { create(:location, company: company, name: "Main Branch") }
  let(:last_week) { Date.current.beginning_of_week - 1.week }

  before do
    Current.company = company
    sign_in owner
    @burger = create(:menu_item, company: company, name: "Burger")
    @tea = create(:menu_item, company: company, name: "Tea")
    order = create(:order, user: owner, company: company, location: branch, status: "completed",
                           business_date: last_week + 1)
    create(:order_item, order: order, menu_item: @burger, quantity: 8, unit_price_cents: 1000)
  end

  def rows
    Nokogiri::HTML(response.body).css("[data-testid=menu-trends-row]").map { |tr| tr.css("td").map { |td| td.text.squish } }
  end

  it "ranks last week's items, flags the ones not selling and explains the warm-up" do
    get admin_accounting_menu_trends_path

    expect(response).to have_http_status(:ok)
    expect(rows.map(&:first)).to eq(%w[Burger Tea])
    expect(rows.last[2]).to eq(I18n.t("accounting.menu_trends.buckets.no_sales.name", locale: :ar))
    expect(response.body).to include('data-testid="menu-trends-warm-up"')
    expect(response.body).to include(admin_menu_item_path(@burger))
  end

  it "narrows to one bucket" do
    get admin_accounting_menu_trends_path(bucket: "no_sales")
    expect(rows.map(&:first)).to eq(["Tea"])
  end

  it "exports CSV" do
    get admin_accounting_menu_trends_path(format: :csv)

    expect(response.media_type).to eq("text/csv")
    lines = CSV.parse(response.body)
    expect(lines.size).to eq(3)
    expect(lines[1].first(4)).to eq(["Burger", lines[1][1], nil, "8"])
  end

  it "is listed in the reports hub" do
    get admin_reports_path
    expect(response.body).to include(admin_accounting_menu_trends_path)
  end
end
