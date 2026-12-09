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
    link = doc.at("[data-testid=usage-items] tbody td a")
    expect(link.text).to eq("Rice box")
    expect(link["href"]).to eq(admin_menu_item_path(box, tab: "sales", start_date: "2026-11-21", end_date: "2026-11-21"))
    expect(link["data-turbo-frame"]).to eq("_top")
  end

  it "totals the items in a footer row and charts units and revenue per day" do
    get admin_accounting_usage_reports_path(range)
    total = doc.at("[data-testid=usage-items-total] tr").css("td").map { |td| td.text.squish }
    expect(total.values_at(1, 2, 4)).to eq(["2", "20.00", "1.00"])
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

  context "with a Double choice sold the next day" do
    let(:two_days) { { start_date: "2026-11-21", end_date: "2026-11-22" } }

    before do
      size = ModifierGroup.create!(company: company, name: "Size")
      double = size.modifiers.create!(company: company, name: "Double", price_adjustment_cents: 500)
      MenuItemModifierGroup.create!(menu_item: box, modifier_group: size, position: 0)
      ModifierRecipe.create!(modifier: double, ingredient: rice, quantity: 0.25, unit: "kg")
      at = Time.zone.local(2026, 11, 22, 13, 0)
      order = create(:order, user: owner, company: company, status: "completed", business_date: Date.new(2026, 11, 22),
                             subtotal_cents: 1500, total_cents: 1500, created_at: at, placed_at: at)
      line = create(:order_item, order: order, menu_item: box, quantity: 1, unit_price_cents: 1000)
      OrderItemModifier.create!(order_item: line, modifier: double, name: "Double", price_adjustment_cents: 500)
    end

    def cells(rows) = rows.map { |tr| tr.css("td").map { |td| td.text.squish } }

    it "opens each item's choices with their own cost, the rest as no choice" do
      get admin_accounting_usage_reports_path(two_days)
      expect(cells(doc.css("[data-testid=usage-choice]"))).to eq([
        ["Double", "1", "15.00", "33%", "1.00", "6.7%"],
        [I18n.t("accounting.sales_reports.no_choice", locale: :ar), "2", "20.00", "67%", "1.00", "5.0%"]
      ])
      expect(doc.at("tr[data-row-groups-sub]").text.squish).to eq("Size")
    end

    it "groups per business day, adding up to the total" do
      get admin_accounting_usage_reports_path(two_days.merge(group: "day"))
      days = cells(doc.css("[data-testid=usage-days] tbody tr"))
      expect(days.map { |d| d[1..] }).to eq([["1", "1", "15.00", "1.00", "6.7%"], ["1", "2", "20.00", "1.00", "5.0%"]])
      expect(cells(doc.css("[data-testid=usage-items-total] tr")).first[1..3]).to eq(["3", "35.00", "2.00"])
      expect(doc.at("input[name=group][form=usage-report-filters]")["value"]).to eq("day")

      get admin_accounting_usage_reports_path(two_days.merge(group: "day", sort: "units", dir: "desc"))
      expect(cells(doc.css("[data-testid=usage-days] tbody tr")).map { |d| d[2] }).to eq(%w[2 1])
    end

    it "exports the choices and the days" do
      get admin_accounting_usage_reports_path(two_days.merge(format: :csv))
      expect(response.body).to include("    Size: Double,1")
      expect(response.body).to include("2026-11-22,1,1")
    end
  end

  it "falls back to the items tab for an unknown tab" do
    get admin_accounting_usage_reports_path(range.merge(tab: "nope"))
    expect(doc.at("[data-testid=tab-items]")["aria-current"]).to eq("page")
  end
end
