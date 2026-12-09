# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Admin::Accounting sales & consumption report", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { create(:company) }
  let(:owner) { create(:user, :owner, company: company, wages_account_code: 2501) }
  let(:rice) { create(:ingredient, company: company, name: "Rice", cost_per_unit_cents: 200) }
  let(:box) { create(:menu_item, company: company, name: "Rice box", base_price_cents: 1000) }
  let(:range) { { start_date: "2026-11-21", end_date: "2026-11-21" } }

  before do
    Current.company = company
    sign_in owner
    Recipe.create!(menu_item: box, ingredient: rice, quantity_used: 0.25, unit: "kg")
    at = Time.zone.local(2026, 11, 21, 13, 10)
    order = create(:order, user: owner, company: company, status: "completed",
                           subtotal_cents: 2000, total_cents: 2000, created_at: at, placed_at: at)
    create(:order_item, order: order, menu_item: box, quantity: 2, unit_price_cents: 1000)
  end

  def doc = Nokogiri::HTML(response.body)

  it "opens on the menu items tab, each item linking to its Sales tab for the same range" do
    get admin_accounting_usage_reports_path(range)
    expect(response).to have_http_status(:ok)
    expect(doc.at("[data-testid=tab-items]")["aria-current"]).to eq("page")
    expect(doc.at("[data-testid=usage-consumption]")).to be_nil
    link = doc.at("[data-testid=usage-items] a")
    expect(link.text).to eq("Rice box")
    expect(link["href"]).to eq(admin_menu_item_path(box, tab: "sales", start_date: "2026-11-21", end_date: "2026-11-21"))
    expect(link["data-turbo-frame"]).to eq("_top")
  end

  it "shows the ingredients on the consumption tab and keeps the tab on Apply" do
    get admin_accounting_usage_reports_path(range.merge(tab: "consumption"))
    expect(doc.at("[data-testid=tab-consumption]")["aria-current"]).to eq("page")
    expect(doc.at("[data-testid=usage-items]")).to be_nil
    expect(doc.at("[data-testid=usage-consumption]").text).to include("Rice")
    expect(doc.at("input[name=tab][form=usage-report-filters]")["value"]).to eq("consumption")
    expect(doc.css("form#usage-report-filters input[name=tab]")).to be_empty
  end

  it "falls back to the items tab for an unknown tab" do
    get admin_accounting_usage_reports_path(range.merge(tab: "nope"))
    expect(doc.at("[data-testid=tab-items]")["aria-current"]).to eq("page")
  end
end
