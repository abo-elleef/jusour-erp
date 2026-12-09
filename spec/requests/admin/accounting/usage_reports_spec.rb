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

  it "totals the items in a footer row and charts units and revenue per day" do
    get admin_accounting_usage_reports_path(range)
    total = doc.at("[data-testid=usage-items-total] tr").css("td").map { |td| td.text.squish }
    expect(total[1..3]).to eq(["2", "20.00", "1.00"])
    expect(doc.at("[data-testid=sales-chart]")).to be_present
    chart = controller.instance_variable_get(:@sales_chart)
    expect(chart.units).to eq("2026-11-21" => 2.0)
    expect(chart.revenue).to eq("2026-11-21" => 20.0)
  end

  it "shows the ingredients on the consumption tab and keeps the tab on Apply" do
    get admin_accounting_usage_reports_path(range.merge(tab: "consumption"))
    expect(doc.at("[data-testid=tab-consumption]")["aria-current"]).to eq("page")
    expect(doc.at("[data-testid=usage-items]")).to be_nil
    expect(doc.at("[data-testid=usage-consumption]").text).to include("Rice")
    expect(doc.at("input[name=tab][form=usage-report-filters]")["value"]).to eq("consumption")
    expect(doc.css("form#usage-report-filters input[name=tab]")).to be_empty
  end

  context "with a menu category picked" do
    let(:drinks) { create(:category, company: company, name: "Drinks") }
    let(:sugar) { create(:ingredient, company: company, name: "Sugar", cost_per_unit_cents: 100) }
    let(:tea) { create(:menu_item, company: company, name: "Tea", base_price_cents: 500, category: drinks) }

    before do
      Recipe.create!(menu_item: tea, ingredient: sugar, quantity_used: 0.01, unit: "kg")
      at = Time.zone.local(2026, 11, 21, 14, 0)
      order = create(:order, user: owner, company: company, status: "completed",
                             subtotal_cents: 500, total_cents: 500, created_at: at, placed_at: at)
      create(:order_item, order: order, menu_item: tea, quantity: 1, unit_price_cents: 500)
    end

    it "lists only that category's items and keeps the category on the tab links and export" do
      get admin_accounting_usage_reports_path(range.merge(category_id: drinks.id))
      expect(doc.css("[data-testid=usage-items] tbody tr td:first-child").map { |td| td.text.strip }).to eq(["Tea"])
      expect(doc.at("select[name=category_id] option[selected]")["value"]).to eq(drinks.id.to_s)
      expect(doc.at("[data-testid=tab-consumption]")["href"]).to include("category_id=#{drinks.id}")
      expect(doc.css("a[href*='format=csv'], a[href*='.csv']").map { |a| a["href"] }.join).to include("category_id=#{drinks.id}")
    end

    it "shows only that category's ingredients, theoretical only" do
      get admin_accounting_usage_reports_path(range.merge(category_id: drinks.id, tab: "consumption"))
      section = doc.at("[data-testid=usage-consumption]")
      expect(section.css("tbody tr td:first-child").map { |td| td.text.strip }).to eq(["Sugar"])
      expect(section.css("thead th").size).to eq(3)
    end

    it "exports the same filtered rows" do
      get admin_accounting_usage_reports_path(range.merge(category_id: drinks.id, format: :csv))
      expect(response.body).to include("Tea")
      expect(response.body).not_to include("Rice box")
      expect(response.body).to include("Sugar")
    end
  end

  it "falls back to the items tab for an unknown tab" do
    get admin_accounting_usage_reports_path(range.merge(tab: "nope"))
    expect(doc.at("[data-testid=tab-items]")["aria-current"]).to eq("page")
  end
end
