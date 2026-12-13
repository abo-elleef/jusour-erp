# frozen_string_literal: true

require "rails_helper"

# Customers > At risk lists the signed-in user's OWN assigned clients who are
# overdue or recently lost, and sales reps reach no sales report at all.
RSpec.describe "Customers > At risk, and no sales reports for reps", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { create(:company, business_type: "distribution") }
  before { Current.company = company }
  let(:owner) { create(:user, :owner, company: company, name: "Owner") }
  let(:rep_role) do
    Role.create!(company: company, name: "Sales rep", key: "rep",
                 permissions: %w[dashboard:view customers:manage leads:view leads:manage leads:reports])
  end
  let(:boss_role) do
    Role.create!(company: company, name: "Sales manager", key: "boss",
                 permissions: %w[dashboard:view customers:manage leads:view leads:reports sales:see_all])
  end
  let(:rep) { create(:user, company: company, role: "custom", role_id: rep_role.id, name: "Rep Alpha") }
  let(:other_rep) { create(:user, company: company, role: "custom", role_id: rep_role.id, name: "Rep Bravo") }
  let(:boss) { create(:user, company: company, role: "custom", role_id: boss_role.id, name: "Boss") }

  let(:location) { create(:location, company: company) }
  let(:category) { create(:ingredient_category, company: company) }
  let(:item) { create(:ingredient, company: company, ingredient_category: category, name: "Kit", unit: "pieces") }

  # Bought every 10 days, then nothing for ~80 days: at risk under the defaults.
  def regular_buyer(name, assigned_user:)
    customer = create(:customer, company: company, name: name, customer_type: "commercial", assigned_user: assigned_user)
    [110, 100, 90, 80].each do |days_ago|
      inv = CustomerInvoice.new(company: company, customer: customer, user: owner, salesperson: owner,
        location: location, invoice_date: Date.current - days_ago)
      inv.customer_invoice_lines.build(ingredient: item, quantity: 1, unit: item.unit, unit_price_cents: 1_000)
      inv.save!
      inv.update_columns(status: "historical")
    end
    customer
  end

  before do
    regular_buyer("Alpha Clinic", assigned_user: rep)
    regular_buyer("Bravo Clinic", assigned_user: other_rep)
    regular_buyer("Boss Clinic", assigned_user: boss)
  end

  describe "Customers > At risk" do
    it "shows a rep only their own assigned clients" do
      sign_in rep
      get admin_customers_at_risk_path(locale: "en")

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Alpha Clinic")
      expect(response.body).not_to include("Bravo Clinic")
      expect(response.body).not_to include("Boss Clinic")
    end

    it "links each client, and the last invoice date to that invoice" do
      alpha = Customer.find_by!(name: "Alpha Clinic")
      last = CustomerInvoice.where(customer: alpha).order(invoice_date: :desc).first

      sign_in rep
      get admin_customers_at_risk_path(locale: "en")

      expect(response.body).to include(%(href="#{admin_customer_path(alpha)}"))
      expect(response.body).to include(%(href="#{admin_sales_customer_invoice_path(last)}"))
    end

    it "shows the owner and a see-all manager every client, with a salesperson filter" do
      [owner, boss].each do |user|
        sign_in user
        get admin_customers_at_risk_path(locale: "en")

        expect(response.body).to include("Alpha Clinic", "Bravo Clinic", "Boss Clinic")
        expect(response.body).to include(%(name="assigned_user_id"))
      end
    end

    it "narrows a manager's list to one salesperson" do
      sign_in boss
      get admin_customers_at_risk_path(locale: "en", assigned_user_id: other_rep.id)

      expect(response.body).to include("Bravo Clinic")
      expect(response.body).not_to include("Alpha Clinic")
      expect(response.body).not_to include("Boss Clinic")
    end

    it "gives a rep no salesperson filter and ignores one in the URL" do
      sign_in rep
      get admin_customers_at_risk_path(locale: "en", assigned_user_id: other_rep.id)

      expect(response.body).not_to include(%(name="assigned_user_id"))
      expect(response.body).to include("Alpha Clinic")
      expect(response.body).not_to include("Bravo Clinic")
    end

    it "keeps the chosen periods" do
      sign_in rep
      get admin_customers_at_risk_path(locale: "en", lost_after: "1", within: "12")

      expect(response.body).to include(%(<option selected="selected" value="1">))
      expect(response.body).to include(%(<option selected="selected" value="12">))
      expect(response.body).to include(I18n.t("sales.customer_insights.status.lost", locale: "en"))
    end

    it "is a sub-menu under Customers" do
      sign_in rep
      get admin_customers_path(locale: "en")

      expect(response.body).to include(%(href="#{admin_customers_at_risk_path}"))
      expect(response.body).to include(I18n.t("nav.customers_menu.all", locale: "en"))
    end

    it "is not there for a restaurant" do
      company.update!(business_type: "restaurant", feature_overrides: {})
      sign_in owner

      get admin_customers_at_risk_path
      expect(response).to redirect_to(admin_root_path)
    end
  end

  describe "sales reports" do
    let(:report_paths) do
      [admin_sales_reports_path, admin_sales_customer_statements_path,
       admin_sales_customer_insights_path, admin_sales_lead_reports_path]
    end

    before { company.update!(feature_overrides: (company.feature_overrides || {}).merge("leads" => true)) }

    it "refuses a rep every one of them, even by URL" do
      sign_in rep

      report_paths.each do |path|
        get path
        expect(response).to redirect_to(admin_root_path), path
      end
    end

    it "hides them from a rep's Reports page and dashboard" do
      sign_in rep

      get admin_reports_path
      expect(response).to redirect_to(admin_root_path)

      get admin_root_path(locale: "en")
      expect(response.body).not_to include(%(href="#{admin_sales_reports_path}"))
      expect(response.body).not_to include(%(href="#{admin_reports_path}"))
    end

    it "keeps them for a manager" do
      sign_in boss

      report_paths.each do |path|
        get path
        expect(response).to have_http_status(:ok), path
      end
    end
  end
end
