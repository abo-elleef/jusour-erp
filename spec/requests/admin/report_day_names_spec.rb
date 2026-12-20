# frozen_string_literal: true

require "rails_helper"

# Per-day rows on the reports name their weekday. 2026-11-21 is a Saturday,
# 2026-12-11 a Friday.
RSpec.describe "Day names on the admin reports", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { create(:company) }
  let(:owner) { create(:user, :owner, company: company, wages_account_code: 2501) }
  let(:saturday) { Date.new(2026, 11, 21) }
  let(:range) { { start_date: saturday, end_date: saturday } }

  before do
    Current.company = company
    sign_in owner
  end

  def doc = Nokogiri::HTML(response.body)
  def texts(css) = doc.css(css).map { |node| node.text.squish }

  def sale
    at = Time.zone.local(2026, 11, 21, 13, 10)
    order = create(:order, user: owner, company: company, status: "completed",
                           subtotal_cents: 2000, total_cents: 2000, created_at: at, placed_at: at)
    create(:order_item, order: order, menu_item: create(:menu_item, company: company), quantity: 2, unit_price_cents: 1000)
  end

  it "online menu visits, by day, in Arabic and English, with the CSV date unchanged" do
    friday = Date.new(2026, 12, 11)
    time = friday.in_time_zone.change(hour: 12)
    MenuVisit.create!(location: online_branch(company), visitor_id: "a", source: "direct", business_date: friday,
                      ordering_open: true, furthest_step: 0, started_at: time, last_seen_at: time)
    dates = { start_date: friday, end_date: friday }

    get admin_accounting_menu_funnels_path(dates)
    expect(texts("[data-testid=menu-funnel-row] td:first-child")).to eq(["11-12-2026 الجمعة"])
    get admin_accounting_menu_funnels_path(dates.merge(locale: "en"))
    expect(texts("[data-testid=menu-funnel-row] td:first-child")).to eq(["2026-12-11 Fri"])
    get admin_accounting_menu_funnels_path(dates.merge(format: :csv))
    expect(CSV.parse(response.body)[1].first).to eq("2026-12-11")
  end

  it "sales report: the day table and the chart's hover title" do
    sale
    get admin_accounting_sales_reports_path(range.merge(locale: "en"))
    expect(texts("[data-tab-panel=day] tbody td:first-child")).to eq(["21/11/2026 Sat"])
    chart = doc.at("[data-chart-tooltip-chart-id-value=sales-by-day-chart]")
    expect(JSON.parse(chart["data-chart-tooltip-titles-value"])).to eq(["Nov 21, 2026 Sat"])
    expect(chart.at("#sales-by-day-chart")).to be_present
  end

  it "sales and consumption by day: the link and both chart measures" do
    sale
    get admin_accounting_usage_reports_path(range.merge(group: "day", locale: "en"))
    expect(texts("a[href*='start_date=2026-11-21'] .whitespace-nowrap")).to eq(["2026-11-21 Sat"])
    %w[revenue units].each do |measure|
      chart = doc.at("[data-chart-tooltip-chart-id-value=sales-chart-#{measure}]")
      expect(JSON.parse(chart["data-chart-tooltip-titles-value"])).to eq(["21 Nov Sat"])
      expect(chart.at("#sales-chart-#{measure}")).to be_present
    end
  end

  it "general ledger: opening, lines and closing" do
    cash = Treasury.create!(name: "Main safe", treasury_type: "safe", balance_cents: 0, opening_balance_cents: 0, company: company)
    JournalEntry.create!(company: company, created_by: owner, date: saturday, description: "Cash sale",
                         entry_number: "JE-R-0001", lines_attributes: [
                           { account_code: cash.to_account.code, account_name: cash.name, account_type: "asset",
                             debit_cents: 100, credit_cents: 0, treasury_id: cash.id },
                           { account_code: 4001, account_name: "Sales", account_type: "revenue", debit_cents: 0, credit_cents: 100 }
                         ])
    get general_ledger_admin_accounting_ledger_reports_path(range.merge(account: "t:#{cash.id}", locale: "en"))
    expect(texts("td:first-child").count("Nov 21, 2026 Sat")).to eq(3)
  end

  it "distributor daily sales" do
    company.update!(business_type: "distribution")
    item = create(:ingredient, company: company, unit: "pieces")
    invoice = CustomerInvoice.new(company: company, customer: create(:customer, company: company), user: owner, salesperson: owner,
                                  location: create(:location, company: company), invoice_date: saturday)
    invoice.customer_invoice_lines.build(ingredient: item, quantity: 1, unit: "pieces", unit_price_cents: 100)
    invoice.save!
    invoice.update_columns(status: "historical")

    get admin_sales_reports_path(range.merge(section: "daily", locale: "en")), headers: { "Turbo-Frame" => "report-daily" }
    expect(texts("[data-sort-key=date][data-sort-value='2026-11-21']")).to eq(["Nov 21, 2026 Sat"])
  end
end
