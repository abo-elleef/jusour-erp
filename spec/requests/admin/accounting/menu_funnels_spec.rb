# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Admin::Accounting menu visits report", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { create(:company) }
  let(:owner) { create(:user, :owner, company: company, wages_account_code: 2501) }
  let(:branch) { online_branch(company) }
  let(:day) { Date.new(2026, 12, 10) }
  let(:range) { { start_date: day, end_date: day + 1 } }

  before do
    Current.company = company
    sign_in owner
  end

  def visit(visitor, step, on: day, open: true, source: "direct", location: branch, hour: 12)
    time = on.in_time_zone.change(hour: hour)
    MenuVisit.create!(location: location, visitor_id: visitor, source: source, business_date: on, ordering_open: open,
                      furthest_step: MenuVisit::STEPS.index(step), started_at: time, last_seen_at: time)
  end

  def order(visit, phone:, status: "pending")
    OnlineOrderRequest.create!(location: visit.location, menu_visit: visit, phone: phone, status: status, customer_name: "Mona",
                               fulfillment: "pickup", expires_at: visit.started_at + 10.minutes, created_at: visit.started_at)
  end

  def cells(testid) = Nokogiri::HTML(response.body).css("[data-testid=#{testid}]").map { |tr| tr.css("td").map { |td| td.text.squish } }

  it "counts each step, new and repeat visits, and keeps closed visits apart" do
    visit("a", "menu", on: day - 5) # before the range: makes a's next visit a repeat
    visit("a", "menu")
    visit("b", "basket")
    order(visit("c", "sent"), phone: "01000000001", status: "accepted")
    order(visit("d", "sent"), phone: "01000000002", status: "rejected")
    visit("e", "menu", open: false)

    get admin_accounting_menu_funnels_path(range)
    expect(response).to have_http_status(:ok)
    # visits, (bar), % of visits, % of previous, new, repeat
    expect(cells("menu-funnel-step").map { |row| row.drop(1) }).to eq([
      ["4", "", "100.0%", "—", "3", "1"],
      ["3", "", "75.0%", "75.0%", "3", "0"],
      ["3", "", "75.0%", "100.0%", "3", "0"],
      ["2", "", "50.0%", "66.7%", "2", "0"],
      ["2", "", "50.0%", "100.0%", "2", "0"],
      ["1", "", "25.0%", "50.0%", "1", "0"]
    ])
    expect(cells("menu-funnel-totals").first.last).to eq("1")
  end

  it "joins two browsers that ordered with one phone into one returning person" do
    order(visit("phone", "sent"), phone: "01000000001")
    order(visit("laptop", "sent", on: day + 1), phone: "01000000001")

    get admin_accounting_menu_funnels_path(range)
    # visitors, six steps, new, repeat, closed
    expect(cells("menu-funnel-totals").first.drop(1)).to eq(%w[1 2 2 2 2 2 0 1 1 0])
  end

  it "breaks down by source and branch, filters, and exports CSV" do
    other = online_branch(company)
    visit("a", "menu", source: "facebook")
    visit("b", "menu", source: "qr", location: other)
    visit("c", "menu", source: "qr", location: other)

    get admin_accounting_menu_funnels_path(range.merge(group: "source"))
    expect(cells("menu-funnel-row").map { |r| r.values_at(0, 2) })
      .to eq([[I18n.t("accounting.menu_funnels.sources.qr", locale: :ar), "2"], [I18n.t("accounting.menu_funnels.sources.facebook", locale: :ar), "1"]])

    get admin_accounting_menu_funnels_path(range.merge(group: "location", source: "qr"))
    expect(cells("menu-funnel-row").map(&:first)).to eq([other.name])

    get admin_accounting_menu_funnels_path(range.merge(location_id: branch.id, format: :csv))
    expect(CSV.parse(response.body)[1].first(3)).to eq([day.to_s, "1", "1"])
  end

  it "says why checkouts stopped and which refusals were shown" do
    label = ->(key, **args) { I18n.t("accounting.menu_funnels.#{key}", locale: :ar, **args) }
    visit("a", "checkout").update!(fulfillment: "delivery", last_field: "address", last_refusal: "missing_area", refusals: { "missing_area" => 2 })
    visit("b", "checkout").update!(fulfillment: "delivery", last_field: "phone")
    visit("c", "checkout").update!(fulfillment: "pickup", last_field: "phone")
    visit("d", "checkout").update!(fulfillment: "pickup")
    visit("e", "checkout")
    visit("f", "sent").update!(fulfillment: "pickup", last_field: "phone", last_refusal: "missing_area", refusals: { "missing_area" => 1 })
    visit("g", "checkout", open: false).update!(fulfillment: "pickup")

    get admin_accounting_menu_funnels_path(range.merge(group: "stops"))
    expect(cells("menu-checkout-row")).to eq([
      [label.call("stops.at_field", field: label.call("fields.phone")), "2", "40.0%", "1", "1"],
      [label.call("refusal_codes.missing_area"), "1", "20.0%", "0", "1"],
      [label.call("stops.unrecorded"), "1", "20.0%", "0", "0"],
      [label.call("stops.untouched"), "1", "20.0%", "1", "0"]
    ])

    get admin_accounting_menu_funnels_path(range.merge(group: "refusals"))
    expect(cells("menu-checkout-row")).to eq([[label.call("refusal_codes.missing_area"), "2", "1", "3"]])

    get admin_accounting_menu_funnels_path(range.merge(group: "refusals", source: "qr"))
    expect(cells("menu-checkout-row")).to be_empty

    get admin_accounting_menu_funnels_path(range.merge(group: "refusals", format: :csv))
    expect(CSV.parse(response.body)[1]).to eq([label.call("refusal_codes.missing_area"), "2", "1", "3"])
  end

  it "never shows another company's visits" do
    other = create(:company)
    Current.set(company: other) { visit("x", "menu", location: online_branch(other)) }
    get admin_accounting_menu_funnels_path(range)
    expect(response.body).to include(I18n.t("accounting.menu_funnels.empty", locale: :ar))
  end

  it "is closed to a user without the sales reports" do
    sign_in create(:user, company: company, wages_account_code: 2502)
    get admin_accounting_menu_funnels_path(range)
    expect(response).not_to have_http_status(:ok)
  end
end
