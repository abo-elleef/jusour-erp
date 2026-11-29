# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Admin::Accounting sales report hour × weekday heatmap", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { create(:company) }
  let(:owner) { create(:user, :owner, company: company, wages_account_code: 2501) }
  let(:menu_item) { create(:menu_item, company: company, name: "Burger", base_price_cents: 1000) }

  before do
    Current.company = company
    sign_in owner
  end

  def sale(at, cents)
    order = create(:order, user: owner, company: company, status: "completed",
                           subtotal_cents: cents, total_cents: cents, created_at: at)
    create(:order_item, order: order, menu_item: menu_item, quantity: 1, unit_price_cents: cents)
  end

  def grid(metric)
    table = Nokogiri::HTML(response.body).at("[data-testid=weekday-heatmap-#{metric}]")
    hours = table.css("thead th").map { |th| th.text.squish }[1..-2]
    rows = table.css("[data-testid=weekday-heatmap-row]").map { |tr| tr.css("td").map { |td| td.text.squish } }
    [hours, rows]
  end

  it "averages each weekday × hour over the weekdays in the range, Saturday first, trimmed to busy hours" do
    # Two Saturdays (14th, 21st) and two Sundays in the range; sales only on the 21st and 22nd.
    sale(Time.zone.local(2026, 11, 21, 13, 10), 1_000)
    sale(Time.zone.local(2026, 11, 21, 13, 40), 3_000)
    sale(Time.zone.local(2026, 11, 22, 15, 0), 2_000)

    get admin_accounting_sales_reports_path(start_date: "2026-11-14", end_date: "2026-11-27")

    expect(response).to have_http_status(:ok)
    hours, rows = grid("orders")
    expect(hours.size).to eq(3) # 13:00, 14:00, 15:00
    expect(rows.size).to eq(7)
    expect(rows[0]).to eq(["1", "", "", "1"])   # Saturday: 2 orders at 13:00 over 2 Saturdays
    expect(rows[1]).to eq(["", "", "0.5", "0.5"]) # Sunday
    expect(rows[2..].flatten.reject(&:empty?)).to eq(%w[0 0 0 0 0])

    _, sales = grid("sales")
    expect(sales[0].first).to eq("20") # 4,000 cents over 2 Saturdays = 20 a day
  end

  it "shows a tiny average as <0.1 rather than 0" do
    sale(Time.zone.local(2026, 11, 21, 13, 10), 1_000) # 1 order over 28 Saturdays
    get admin_accounting_sales_reports_path(start_date: "2026-05-09", end_date: "2026-11-21")
    _, rows = grid("orders")
    expect(rows[0].first).to eq("<0.1")
  end

  it "shows an empty note when nothing sold" do
    get admin_accounting_sales_reports_path(start_date: "2026-11-14", end_date: "2026-11-20")
    expect(response.body).to include(I18n.t("accounting.sales_reports.heatmap_empty", locale: :ar))
  end

  describe "one item, its modifier choice and an hour window" do
    let(:rice) { create(:menu_item, company: company, name: "Rice", base_price_cents: 500) }
    let(:size) { ModifierGroup.create!(company: company, name: "Size") }
    let(:large) { size.modifiers.create!(company: company, name: "Large", price_adjustment_cents: 200) }

    def order_at(at, cents)
      create(:order, user: owner, company: company, status: "completed",
                     subtotal_cents: cents, total_cents: cents, created_at: at, placed_at: at)
    end

    def rice_line(order, quantity, large: false)
      line = create(:order_item, order: order, menu_item: rice, quantity: quantity, unit_price_cents: 500)
      line.order_item_modifiers.create!(modifier: self.large, name: "Large", price_adjustment_cents: 200) if large
      line
    end

    before do
      # Saturday 21 Nov: 13:10 rice ×2 (Large) + a burger; 13:40 burger only.
      first = order_at(Time.zone.local(2026, 11, 21, 13, 10), 2_400)
      rice_line(first, 2, large: true)
      create(:order_item, order: first, menu_item: menu_item, quantity: 1, unit_price_cents: 1_000)
      sale(Time.zone.local(2026, 11, 21, 13, 40), 1_000)
      # Saturday 23:30 rice ×1 plain, and 01:20 that night (still Saturday's business day) rice ×3 plain.
      rice_line(order_at(Time.zone.local(2026, 11, 21, 23, 30), 500), 1)
      rice_line(order_at(Time.zone.local(2026, 11, 22, 1, 20), 1_500), 3)
    end

    let(:range) { { start_date: "2026-11-21", end_date: "2026-11-21" } }

    def total_text = Nokogiri::HTML(response.body).at("[data-testid=heatmap-total]")&.text&.squish

    it "counts the item's units and net revenue per cell, placed by business day and hour" do
      get admin_accounting_sales_reports_path(range.merge(heatmap_item: rice.id))

      hours, rows = grid("orders")
      expect(hours.first).to eq(hour_label(13))
      expect(hours.last).to eq(hour_label(1))
      saturday = rows[0]
      expect(saturday.first).to eq("2")   # 13:00: two rice
      expect(saturday[-4]).to eq("1")     # 23:00 (then 00:00, 01:00, total)
      expect(saturday[-2]).to eq("3")     # 01:00, still Saturday's business day
      expect(saturday.last).to eq("6")
      expect(rows[1..].flatten.reject(&:empty?)).to all(eq("0"))

      _, sales = grid("sales")
      expect(sales[0].first).to eq("14") # 2 × (5 + 2)
      expect(total_text).to include("Rice", "6", "3")
    end

    it "keeps only lines sold with the picked choice" do
      get admin_accounting_sales_reports_path(range.merge(heatmap_item: rice.id, heatmap_choice: %w[Size Large].to_json))
      _, rows = grid("orders")
      expect(rows[0].last).to eq("2")
      expect(response.body).to include("Size: Large")
    end

    it "ignores a choice the item does not have" do
      get admin_accounting_sales_reports_path(range.merge(heatmap_item: rice.id, heatmap_choice: %w[Size Huge].to_json))
      _, rows = grid("orders")
      expect(rows[0].last).to eq("6")
    end

    it "applies the hour window to every day, across midnight, showing exactly its hours" do
      get admin_accounting_sales_reports_path(range.merge(heatmap_item: rice.id, from_hour: 22, to_hour: 2))
      hours, rows = grid("orders")
      expect(hours).to eq([22, 23, 0, 1].map { |h| hour_label(h) })
      expect(rows[0]).to eq(["", "1", "", "3", "4"])
    end

    it "applies the window to the all-orders grid too, with its total" do
      get admin_accounting_sales_reports_path(range.merge(from_hour: 13, to_hour: 14))
      hours, rows = grid("orders")
      expect(hours).to eq([hour_label(13)])
      expect(rows[0]).to eq(%w[2 2])
      expect(total_text).to include("2")
    end

    it "lists only menu items sold in the range in the picker" do
      get admin_accounting_sales_reports_path(range)
      options = JSON.parse(Nokogiri::HTML(response.body).at("[data-testid=heatmap-filters]")["data-searchable-select-options"])
      expect(options.map { |o| o["label"] }).to eq(%w[Burger Rice])
      expect(options.map { |o| o["value"].to_s }).to eq([menu_item.id, rice.id].map(&:to_s))
    end

    describe "a category" do
      let(:noodles) { create(:menu_item, company: company, name: "Noodles", category: rice.category, base_price_cents: 400) }

      before do
        noodle_order = order_at(Time.zone.local(2026, 11, 21, 23, 10), 400)
        create(:order_item, order: noodle_order, menu_item: noodles, quantity: 1, unit_price_cents: 400)
      end

      it "counts every line of the category's items, with its total" do
        get admin_accounting_sales_reports_path(range.merge(heatmap_category: rice.category_id))

        hours, rows = grid("orders")
        expect(hours.first).to eq(hour_label(13))
        expect(rows[0].first).to eq("2")  # 13:00: two rice; the burger is another category
        expect(rows[0][-4]).to eq("2")    # 23:00: one rice + one noodles
        expect(rows[0].last).to eq("7")
        expect(total_text).to include(rice.category.name, "7")
      end

      it "narrows the item picker to the category's items" do
        get admin_accounting_sales_reports_path(range.merge(heatmap_category: rice.category_id))
        options = JSON.parse(Nokogiri::HTML(response.body).at("[data-testid=heatmap-filters]")["data-searchable-select-options"])
        expect(options.map { |o| o["label"] }).to eq(%w[Noodles Rice])
        categories = Nokogiri::HTML(response.body).css("[data-testid=heatmap-category] option").map(&:text)
        expect(categories).to include(rice.category.name, menu_item.category.name)
      end

      it "ignores a category that sold nothing in the range" do
        get admin_accounting_sales_reports_path(range.merge(heatmap_category: create(:category, company: company).id))
        _, rows = grid("orders")
        expect(rows[0].last).to eq("5") # all five orders on Saturday
      end

      it "renders only the card when the card's frame reloads" do
        get admin_accounting_sales_reports_path(range.merge(heatmap_category: rice.category_id)),
          headers: { "Turbo-Frame" => "weekday-heatmap" }

        expect(response).to have_http_status(:ok)
        html = Nokogiri::HTML(response.body)
        expect(html.at("turbo-frame#weekday-heatmap")).to be_present
        expect(html.css("[data-tab-panel=day]")).to be_empty
        _, rows = grid("orders")
        expect(rows[0].last).to eq("7")
      end
    end

    def hour_label(hour) = ApplicationController.helpers.extend(HourlyChartHelper).hour_axis_label(hour)
  end
end
