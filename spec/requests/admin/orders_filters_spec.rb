# frozen_string_literal: true

require "rails_helper"

# Every list filter on the admin orders page takes several values.
RSpec.describe "Admin orders filters", type: :request do
  include Devise::Test::IntegrationHelpers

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
end
