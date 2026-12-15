# frozen_string_literal: true

require "rails_helper"

# Every list filter on the admin orders page takes several values.
RSpec.describe "Admin orders filters", type: :request do
  include Devise::Test::IntegrationHelpers
  include ActiveSupport::Testing::TimeHelpers

  let(:company) { create(:company) }
  let!(:maadi) { create(:location, company: company, name: "Maadi") }
  let!(:zamalek) { create(:location, company: company, name: "Zamalek") }
  let!(:dokki) { create(:location, company: company, name: "Dokki") }
  let(:manager) { create(:user, :manager, company: company) }
  let(:amir) { create(:user, company: company, role: "cashier", name: "Amir") }
  let(:ann) { create(:customer, company: company, name: "Ann", phone: "01011112222") }

  before do
    Current.company = company
    sign_in manager
  end

  def make(location, user: manager, type: "pickup", status: "submitted", customer: nil)
    create(:order, user: user, customer: customer, company: company, location: location,
                   status: status, order_type: type)
  end

  def listed(**params)
    get admin_orders_path(params)
    expect(response).to have_http_status(:ok)
    page.css("tbody tr td:first-child a").map { |a| a["href"][%r{/admin/orders/([^?]+)}, 1] }
  end

  def page = Nokogiri::HTML(response.body)

  def ticked(name)
    page.css("[data-testid=orders-filter-#{name}] li input[checked]").map { |box| box["value"] }
  end

  let!(:o1) { make(maadi, user: amir, customer: ann) }
  let!(:o2) { make(zamalek, type: "delivery") }
  let!(:o3) { make(dokki, type: "table") }

  it "lists everything, with every branch offered, when nothing is picked" do
    expect(listed).to contain_exactly(o1.id, o2.id, o3.id)
    expect(page.css("[data-testid=orders-filter-location_id] li input").map { |b| b["value"] })
      .to contain_exactly(maadi.id, zamalek.id, dokki.id)
  end

  it "filters by one or several locations and keeps them ticked" do
    expect(listed(q: { location_id_in: [maadi.id] })).to eq([o1.id])
    expect(listed(q: { location_id_in: [maadi.id, zamalek.id] })).to contain_exactly(o1.id, o2.id)
    expect(ticked("location_id")).to contain_exactly(maadi.id, zamalek.id)
  end

  it "takes several values in the other filters, and combines filters" do
    expect(listed(q: { order_type_in: %w[delivery table] })).to contain_exactly(o2.id, o3.id)
    expect(listed(q: { user_id_in: [amir.id] })).to eq([o1.id])
    expect(listed(q: { customer_id_in: [ann.id] })).to eq([o1.id])
    expect(listed(q: { status_in: %w[submitted completed], source_in: %w[pos online] })).to contain_exactly(o1.id, o2.id, o3.id)
    expect(listed(q: { order_type_in: %w[delivery table], location_id_in: [dokki.id] })).to eq([o3.id])
  end

  it "still reads a single-value link and shows it ticked" do
    expect(listed(q: { location_id_eq: zamalek.id, order_type_eq: "delivery" })).to eq([o2.id])
    expect(ticked("location_id")).to eq([zamalek.id])
    expect(ticked("order_type")).to eq(%w[delivery])
  end

  it "keeps a picked customer in the list when the shipped ones do not hold it" do
    stub_const("Admin::OrdersController::CUSTOMER_OPTIONS_LIMIT", 0)
    listed(q: { customer_id_in: [ann.id] })
    expect(ticked("customer_id")).to eq([ann.id])
  end

  it "finds any customer by name or phone" do
    [ann.name, "1111222"].each do |query|
      get customer_search_admin_orders_path(q: query)
      expect(response.parsed_body).to eq([{ "value" => ann.id, "label" => "Ann", "keywords" => "01011112222" }])
    end
  end

  describe "the day" do
    let(:today) { BusinessDay.today }

    def move(order, date) = order.update_columns(business_date: date)

    def date_field = page.at("input[type=date][name=date]")["value"]

    it "opens on today's business day, not the calendar day the order was rung up" do
      move(o1, today - 1)

      expect(listed).to contain_exactly(o2.id, o3.id)
      expect(date_field).to eq(today.iso8601)
      expect(page.css("a").map { |a| a["href"].to_s }.grep(/focus=/)).to be_empty
    end

    it "is still yesterday's business day after midnight, until the day starts" do
      travel_to Time.zone.local(2026, 12, 10, 23, 0)
      late = make(maadi)
      travel_to Time.zone.local(2026, 12, 11, 1, 0)

      expect(listed).to eq([late.id])
      expect(date_field).to eq("2026-12-10")
    ensure
      travel_back
    end

    it "takes each branch's own current day as today" do
      zamalek.update!(business_day_mode: "manual")
      LocationOperatingDay.create!(company: company, location: zamalek, business_date: today - 1, opened_at: 1.day.ago)
      move(o2, today - 1) # Zamalek has not advanced its day
      move(o3, today - 1) # Dokki has

      expect(listed).to contain_exactly(o1.id, o2.id)
      expect(listed(date: today.iso8601)).to contain_exactly(o1.id, o2.id)
      expect(listed(q: { location_id_in: [dokki.id] })).to be_empty
      expect(listed(date: (today - 1).iso8601)).to contain_exactly(o2.id, o3.id)
    end

    it "shows every day for an empty date, and keeps that when sorting and opening an order" do
      move(o1, today - 30)

      expect(listed(date: "")).to contain_exactly(o1.id, o2.id, o3.id)
      expect(page.css("thead a").map { |a| a["href"] }).to all(include("date=&"))

      get page.css("tbody tr td:first-child a").first["href"]
      expect(page.css("a").map { |a| a["href"] }).to include("/admin/orders?date=")
    end

    it "does not narrow a report link's own date range to today" do
      move(o1, today - 3)
      range = { business_date_gteq: (today - 5).iso8601, business_date_lteq: (today - 2).iso8601 }

      expect(listed(q: range)).to eq([o1.id])
    end
  end
end
