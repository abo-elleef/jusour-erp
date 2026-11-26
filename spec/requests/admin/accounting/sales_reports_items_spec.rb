# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Admin::Accounting sales report items view", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { create(:company) }
  let(:owner) { create(:user, :owner, company: company, wages_account_code: 2501) }
  let(:mains) { create(:category, company: company, name: "Mains") }
  let(:drinks) { create(:category, company: company, name: "Drinks") }

  before do
    Current.company = company
    sign_in owner
    burger = create(:menu_item, company: company, category: mains, name: "Burger", base_price_cents: 1000)
    cola = create(:menu_item, company: company, category: drinks, name: "Cola", base_price_cents: 300)
    order = create(:order, user: owner, company: company, status: "completed",
                           subtotal_cents: 2300, total_cents: 2300,
                           # Noon, so the order falls on today's business day whatever time the suite runs.
                           created_at: Time.zone.now.change(hour: 12))
    create(:order_item, order: order, menu_item: burger, quantity: 2, unit_price_cents: 1000)
    create(:order_item, order: order, menu_item: cola, quantity: 1, unit_price_cents: 300)
  end

  let(:range) { { start_date: Date.current, end_date: Date.current } }

  it "shows the items table" do
    get admin_accounting_sales_reports_path(range)
    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Burger", "Cola")
  end

  it "groups items under their category by default, with units and revenue per category" do
    get admin_accounting_sales_reports_path(range)
    section = response.body[/id="items-sold".*?<\/section>/m]
    groups = section.scan(/data-row-groups-target="group".*?<\/tbody>/m)
    expect(groups.size).to eq(2)

    mains = groups.find { |g| g.include?("Mains") }
    expect(mains).to include("Burger")
    expect(mains).not_to include("Cola")
    expect(mains.gsub(/<[^>]+>/, " ").squish).to match(/Mains \(1\) 2 20\.00/)
  end

  it "uses the flat list when asked, or when a category filter is set" do
    get admin_accounting_sales_reports_path(range.merge(view: "flat"))
    expect(response.body).not_to include('data-row-groups-target="group"')

    get admin_accounting_sales_reports_path(range.merge(item_category: "Drinks"))
    expect(response.body).not_to include('data-row-groups-target="group"')
  end

  it "filters by category" do
    get admin_accounting_sales_reports_path(range.merge(item_category: "Drinks"))
    section = response.body[/id="items-sold".*?<\/section>/m]
    expect(section).to include("Cola")
    expect(section).not_to include("Burger")
  end

  it "sorts, and ignores an unknown sort key or category" do
    get admin_accounting_sales_reports_path(range.merge(view: "flat", sort: "name", dir: "asc"))
    section = response.body[/id="items-sold".*?<\/section>/m]
    expect(section.index("Burger")).to be < section.index("Cola")

    get admin_accounting_sales_reports_path(range.merge(sort: "x; DROP", item_category: "nope"))
    expect(response).to have_http_status(:ok)
  end

  it "includes the items in the CSV export" do
    get admin_accounting_sales_reports_path(range.merge(format: :csv))
    expect(response.body).to include("Burger,Mains,2")
    expect(response.body).to include("Mains,2,")
  end

  describe "modifier choices" do
    before do
      size = ModifierGroup.create!(company: company, name: "Size")
      double = size.modifiers.create!(company: company, name: "Double", price_adjustment_cents: 500)
      line = OrderItem.joins(:menu_item).find_by(menu_items: { name: "Burger" })
      line.order_item_modifiers.create!(modifier: double, name: "Double", price_adjustment_cents: 500)
    end

    it "lists them under the item, hidden until the item is opened, in both views" do
      %w[grouped flat].each do |view|
        get admin_accounting_sales_reports_path(range.merge(view: view))
        section = response.body[/id="items-sold".*?<\/section>/m]
        expect(section).to include("data-row-groups-item=")
        sub_rows = section.scan(/<tr[^>]*data-row-groups-sub=[^>]*>.*?<\/tr>/m)
        expect(sub_rows.map { |r| r.gsub(/<[^>]+>/, " ").squish })
          .to eq(["Size", "Double 2 30.00 — 30.00 100.0%"])
        expect(sub_rows).to all(include("hidden"))
      end
    end

    it "adds them to the CSV export" do
      get admin_accounting_sales_reports_path(range.merge(format: :csv, locale: :en))
      expect(response.body).to include("Item,Category,Modifier group,Choice,Units sold,Before discount,Promo discount,Net")
      expect(response.body).to match(/Burger,Mains,Size,Double,2,/)
    end
  end

  describe "branch filter" do
    let!(:mall) { create(:location, company: company, name: "Mall") }
    let!(:downtown) { create(:location, company: company, name: "Downtown") }

    before do
      tea = create(:menu_item, company: company, category: drinks, name: "Tea", base_price_cents: 200)
      order = create(:order, user: owner, company: company, location: mall, status: "completed",
                             subtotal_cents: 200, total_cents: 200, created_at: Time.zone.now.change(hour: 12))
      create(:order_item, order: order, menu_item: tea, quantity: 1, unit_price_cents: 200)
    end

    it "shows a branch select and narrows the report to that branch" do
      get admin_accounting_sales_reports_path(range)
      expect(response.body).to include(%(name="location_id"), I18n.t("accounting.sales_reports.all_branches", locale: :ar), "Burger", "Tea")
      # The select owns location_id, so it is not also sent as a hidden field
      # (the heatmap's own filter form carries it along, as it should).
      get admin_accounting_sales_reports_path(range.merge(location_id: mall.id))
      outside_heatmap = response.body.sub(/<form[^>]*data-testid="heatmap-filters".*?<\/form>/m, "")
      expect(outside_heatmap).not_to include(%(type="hidden" name="location_id"))
      section = response.body[/id="items-sold".*?<\/section>/m]
      expect(section).to include("Tea")
      expect(section).not_to include("Burger")
    end

    it "names the branch in the CSV" do
      get admin_accounting_sales_reports_path(range.merge(location_id: mall.id, format: :csv, locale: :en))
      expect(response.body).to include("Branch,Mall")
      expect(response.body).not_to include("Burger")
    end
  end
end
