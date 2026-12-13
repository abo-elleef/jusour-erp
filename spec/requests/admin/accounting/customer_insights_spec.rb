# frozen_string_literal: true

require "rails_helper"

# Client insights for a restaurant: under Reports (accounting:reports), read
# from orders, filterable by order type, no salesperson anywhere.
RSpec.describe "Admin restaurant client insights", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { create(:company, business_type: "restaurant") }
  let(:owner) { create(:user, :owner, company: company) }
  let(:branch) { create(:location, company: company) }

  before { Current.company = company }

  def order(customer, date, type: "delivery")
    o = create(:order, company: company, user: owner, location: branch)
    o.update_columns(customer_id: customer.id, status: "completed", order_type: type, business_date: date,
                     subtotal_cents: 10_000, total_cents: 10_000)
    o
  end

  let!(:regular) do
    create(:customer, company: company, name: "Regular Guest").tap do |c|
      [40, 33, 26].each { |ago| order(c, Date.current - ago) }
    end
  end

  it "renders in English and Arabic with order wording and order-type filters" do
    sign_in owner
    get admin_accounting_customer_insights_path(locale: "en")
    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Avg. order", "Delivery")
    expect(response.body).not_to include("translation missing", "Salesperson")

    get admin_accounting_customer_insights_path(locale: "ar")
    expect(response.body).not_to include("translation missing")
  end

  it "lists an overdue regular in At risk, linking their last order" do
    sign_in owner
    get admin_accounting_customer_insights_path(locale: "en", section: "at_risk")

    last = Order.where(customer_id: regular.id).order(:business_date).last
    expect(response.body).to include("Regular Guest", %(href="#{admin_order_path(last)}"))
    expect(response.body).to include(">2 weeks<", %(<option selected="selected" value="30">))
    expect(response.body).not_to include("Salesperson")
  end

  it "loads every tab" do
    sign_in owner
    %w[cohorts top new_clients].each do |section|
      get admin_accounting_customer_insights_path(locale: "en", section: section)
      expect(response).to have_http_status(:ok), section
    end
    get admin_accounting_customer_insights_path(locale: "en", section: "members", kind: "new",
                                                 month: (Date.current - 40).strftime("%Y-%m"))
    expect(response.body).to include("Regular Guest")
  end

  it "is listed on the Reports page" do
    sign_in owner
    get admin_reports_path(locale: "en")
    expect(response.body).to include(%(href="#{admin_accounting_customer_insights_path}"))
  end

  it "needs accounting:reports" do
    role = Role.create!(company: company, name: "Floor", key: "floor", permissions: %w[dashboard:view customers:manage])
    sign_in create(:user, company: company, role: "custom", role_id: role.id)
    get admin_accounting_customer_insights_path
    expect(response).not_to have_http_status(:ok)
  end
end
