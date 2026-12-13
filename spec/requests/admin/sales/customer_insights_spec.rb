# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Admin::Sales::CustomerInsights", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { create(:company, business_type: "distribution") }
  let(:owner) { create(:user, :owner, company: company) }
  let(:location) { create(:location, company: company) }
  let(:category) { create(:ingredient_category, company: company) }
  let(:bond) { create(:ingredient, company: company, ingredient_category: category, name: "Bond", unit: "pieces") }
  let(:clinic) { create(:customer, company: company, name: "Dream Clinic", customer_type: "commercial") }

  before do
    Current.company = company
    sign_in owner
    inv = CustomerInvoice.new(company: company, customer: clinic, user: owner, salesperson: owner,
      location: location, invoice_date: Date.current)
    inv.customer_invoice_lines.build(ingredient: bond, quantity: 1, unit: bond.unit, unit_price_cents: 5_000)
    inv.save!
    inv.update_columns(status: "historical")
  end

  it "renders the monthly table, with the other sections as lazy frames" do
    get admin_sales_customer_insights_path(locale: "en")

    expect(response).to have_http_status(:ok)
    expect(response.body).to include(I18n.t("sales.customer_insights.title", locale: "en"))
    expect(response.body).to include('id="customer-insights-cohorts"')
    expect(response.body).to include('id="customer-insights-members"')
    expect(response.body).not_to include("Dream Clinic")
  end

  it "renders every section" do
    %w[cohorts new_clients at_risk top].each do |section|
      get admin_sales_customer_insights_path(locale: "en", section: section)
      expect(response).to have_http_status(:ok), section
    end

    get admin_sales_customer_insights_path(locale: "en", section: "top")
    expect(response.body).to include("Dream Clinic")
  end

  it "lists the clients behind a monthly number" do
    get admin_sales_customer_insights_path(locale: "en", section: "members", kind: "new",
                                           month: Date.current.strftime("%Y-%m"))
    expect(response.body).to include("Dream Clinic")

    get admin_sales_customer_insights_path(section: "members", kind: "bogus", month: "2026-01")
    expect(response).to have_http_status(:bad_request)
  end

  it "renders in Arabic" do
    get admin_sales_customer_insights_path(locale: "ar")
    expect(response).to have_http_status(:ok)
    expect(response.body).not_to include("translation missing")

    %w[cohorts new_clients at_risk top].each do |section|
      get admin_sales_customer_insights_path(locale: "ar", section: section)
      expect(response.body).not_to include("translation missing"), section
    end
  end

  describe "At risk for each salesperson, over a chosen period" do
    let(:rep) { create(:user, company: company, name: "Rep One") }
    let(:quiet_clinic) { create(:customer, company: company, name: "Quiet Clinic", assigned_user: rep) }

    before do
      [100, 90, 80].each do |days_ago|
        inv = CustomerInvoice.new(company: company, customer: quiet_clinic, user: owner, salesperson: owner,
          location: location, invoice_date: Date.current - days_ago)
        inv.customer_invoice_lines.build(ingredient: bond, quantity: 1, unit: bond.unit, unit_price_cents: 1_000)
        inv.save!
        inv.update_columns(status: "historical")
      end
    end

    it "keeps the chosen periods and the salesperson on the tab" do
      get admin_sales_customer_insights_path(locale: "en", section: "at_risk", lost_after: "6", within: "12",
                                             assigned_user_id: rep.id)

      expect(response.body).to include("Quiet Clinic")
      expect(response.body).to include(%(<option selected="selected" value="6">))
      expect(response.body).to include(%(<option selected="selected" value="12">))
      expect(response.body).to include(%(value="#{rep.id}"))
    end

    it "shows a manager the salesperson picker, and narrows to the unassigned clients" do
      get admin_sales_customer_insights_path(locale: "en")
      expect(response.body).to include('name="assigned_user_id"')

      get admin_sales_customer_insights_path(locale: "en", section: "at_risk", assigned_user_id: "none")
      expect(response.body).not_to include("Quiet Clinic")

      get admin_sales_customer_insights_path(locale: "en", section: "at_risk", assigned_user_id: rep.id)
      expect(response.body).to include("Quiet Clinic")
    end
  end

  it "accepts a month range, either way round" do
    get admin_sales_customer_insights_path(locale: "en", start_month: "2026-06", end_month: "2026-01")
    expect(response).to have_http_status(:ok)
  end

  it "is linked from the reports page" do
    get admin_reports_path(locale: "en")
    expect(response.body).to include(%(href="#{admin_sales_customer_insights_path}"))
  end

  it "is unavailable to a company without credit sales" do
    company.update!(business_type: "restaurant", feature_overrides: {})

    get admin_sales_customer_insights_path
    expect(response).to redirect_to(admin_root_path)
  end
end
