# frozen_string_literal: true

require "rails_helper"

# Staff page "Customers" tab: the customers whose salesperson is this user.
RSpec.describe "Staff page customers tab", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { create(:company, business_type: "distribution") }
  before { Current.company = company }
  let(:owner) { create(:user, :owner, company: company) }
  let(:rep_role) do
    Role.create!(company: company, name: "Sales rep", key: "rep",
                 permissions: %w[dashboard:view customers:manage users:view])
  end
  let(:rep) { create(:user, company: company, role: "custom", role_id: rep_role.id, name: "Rep Alpha") }
  let(:other_rep) { create(:user, company: company, role: "custom", role_id: rep_role.id, name: "Rep Bravo") }

  let!(:mine) { create(:customer, company: company, name: "Alpha Clinic", customer_type: "commercial", assigned_user: rep) }
  let!(:also_mine) { create(:customer, company: company, name: "Zeta Clinic", customer_type: "commercial", assigned_user: rep) }
  let!(:theirs) { create(:customer, company: company, name: "Bravo Clinic", customer_type: "commercial", assigned_user: other_rep) }

  it "lists only the customers assigned to that user, sorted and searchable" do
    sign_in owner
    get_user_tab(rep, "customers")
    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Alpha Clinic", "Zeta Clinic")
    expect(response.body).not_to include("Bravo Clinic")
    expect(response.body.index("Alpha Clinic")).to be < response.body.index("Zeta Clinic")

    get_user_tab(rep, "customers", sort: "name", dir: "desc")
    expect(response.body.index("Zeta Clinic")).to be < response.body.index("Alpha Clinic")

    get_user_tab(rep, "customers", q: "zeta")
    expect(response.body).to include("Zeta Clinic")
    expect(response.body).not_to include("Alpha Clinic")

    get_user_tab(rep, "customers", sort: "ar_balance")
    expect(response).to have_http_status(:ok)
  end

  it "shows the tab in the nav for a distribution company" do
    sign_in owner
    get_user_tab(rep, "overview")
    expect(response.body).to include(I18n.t("staff.show.tabs.customers"))
  end

  it "is hidden for restaurants" do
    company.update!(business_type: "restaurant")
    sign_in owner
    get_user_tab(rep, "overview")
    expect(response.body).not_to include(">#{I18n.t('staff.show.tabs.customers')}<")
  end
end
