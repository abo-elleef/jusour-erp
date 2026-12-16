# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Admin Reports page", type: :request do
  include Devise::Test::IntegrationHelpers

  def sign_in_owner(business_type)
    company = create(:company, business_type: business_type)
    Current.company = company
    sign_in create(:user, :owner, company: company, wages_account_code: 2501)
  end

  def page = Nokogiri::HTML(response.body)

  def groups
    page.css("[data-report-group]").to_h { |g| [g["data-report-group"], g.css("a").map { |a| a["href"] }] }
  end

  def palette_paths
    JSON.parse(page.at_css("body")["data-command-palette-items-value"]).map { |item| item["path"] }
  end

  %w[restaurant distribution].each do |type|
    it "shows a #{type} owner every report they can open, each once and all in the global search" do
      sign_in_owner(type)
      items = nil
      allow_any_instance_of(Admin::ReportsController).to receive(:index).and_wrap_original do |original|
        items = original.receiver.view_context.reports_hub_items
        original.call
      end
      get admin_reports_path

      links = groups.values.flatten
      expect(links.size).to eq(items.size)
      expect(links).to eq(links.uniq)
      expect(links - palette_paths).to be_empty
      expect(palette_paths).to eq(palette_paths.uniq)
    end
  end

  it "groups reports by question: customer debt with sales, supplier debt with purchases, labour cost with staff" do
    sign_in_owner("distribution")
    get admin_reports_path

    expect(groups["sales"]).to include(admin_sales_customer_statements_path, receivable_admin_accounting_aging_reports_path)
    expect(groups["purchases"]).to include(payable_admin_accounting_aging_reports_path)
    expect(groups["staff"]).to include(admin_accounting_labour_cost_reports_path)
    expect(groups).not_to have_key("menu")
  end

  it "gives a restaurant its menu group" do
    sign_in_owner("restaurant")
    get admin_reports_path

    expect(groups["menu"]).to include(admin_accounting_food_costs_path)
  end

  describe "one permission per section" do
    let(:company) { create(:company, business_type: "restaurant") }

    before { Current.company = company }

    def sign_in_with(*permissions)
      role = Role.create!(company: company, name: "Custom #{permissions.join(' ')}", permissions: permissions)
      sign_in create(:user, company: company, role: "custom", role_id: role.id, wages_account_code: 2601)
    end

    it "lists only the ticked sections" do
      sign_in_with("reports:inventory", "reports:staff")
      get admin_reports_path

      expect(groups.keys).to contain_exactly("inventory", "staff")
    end

    it "opens a section's reports with its tick alone, whatever area they live in" do
      sign_in_with("reports:inventory")

      get admin_inventory_reports_movements_path
      expect(response).to have_http_status(:ok)

      get profit_loss_admin_accounting_financial_statements_path
      expect(response).not_to have_http_status(:ok)
    end

    it "still keeps money behind See costs inside a section" do
      sign_in_with("reports:inventory")
      get admin_inventory_reports_valuation_path
      expect(response).not_to have_http_status(:ok)

      sign_in_with("reports:inventory", "inventory:view_costs")
      get admin_inventory_reports_valuation_path
      expect(response).to have_http_status(:ok)
    end

    it "decides a controller with reports in two sections action by action" do
      sign_in_with("reports:purchases")

      get payable_admin_accounting_aging_reports_path
      expect(response).to have_http_status(:ok)

      get receivable_admin_accounting_aging_reports_path
      expect(response).not_to have_http_status(:ok)
    end

    it "opens the staff reports with reports:staff, not payroll:view" do
      sign_in_with("payroll:view")
      get admin_accounting_staff_payments_reports_path
      expect(response).not_to have_http_status(:ok)

      sign_in_with("reports:staff")
      get admin_accounting_staff_payments_reports_path
      expect(response).to have_http_status(:ok)
    end

    it "refuses everyone without a report tick" do
      sign_in_with("inventory:view", "payroll:view", "accounting:ledgers")
      get admin_reports_path

      expect(response).to redirect_to(admin_root_path)
    end
  end

  it "tells the balance sheet and the budgets apart in Arabic" do
    expect(I18n.t("accounting.nav.balance_sheet", locale: :ar)).to eq("الميزانية العمومية")
    expect(I18n.t("accounting.nav.budgets", locale: :ar)).to eq("الموازنات التقديرية")
  end
end
