# frozen_string_literal: true

require "rails_helper"

RSpec.describe "SuperAdmin menu domain", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { create(:company) }
  let!(:super_admin) do
    SuperAdminUser.create!(name: "Root", email: "root@example.com",
      password: "password123", password_confirmation: "password123")
  end

  before { sign_in(super_admin, scope: :super_admin_user) }

  def save_domain(value)
    patch super_admin_company_menu_domain_path(company), params: { company: { menu_domain: value } }
  end

  it "connects and disconnects a restaurant's domain" do
    get edit_super_admin_company_menu_domain_path(company)
    expect(response).to have_http_status(:ok)
    expect(response.body).to include("heroku domains:add")

    save_domain("https://WWW.Crispy-House.com/")
    expect(response).to redirect_to(super_admin_company_path(company))
    expect(company.reload.menu_domain).to eq("www.crispy-house.com")

    get super_admin_company_path(company)
    expect(response.body).to include("https://www.crispy-house.com")

    save_domain("")
    expect(company.reload.menu_domain).to be_nil
  end

  it "refuses a bad domain, a platform host and one already in use" do
    allow(Storefront).to receive(:base_domain).and_return("jusour-erp.com")
    create(:company, menu_domain: "www.taken-menu.com")
    Storefront.create!(company: create(:company, business_type: "distribution"), custom_domain: "www.taken-site.com")

    %w[localhost crispy.jusour-erp.com www.taken-menu.com www.taken-site.com].each do |domain|
      save_domain(domain)
      expect(response).to have_http_status(:unprocessable_content), domain
      expect(company.reload.menu_domain).to be_nil
    end
  end

  it "keeps a menu's domain from being used for a website" do
    company.update!(menu_domain: "www.crispy-house.com")
    storefront = Storefront.new(company: create(:company, business_type: "distribution"), custom_domain: "www.crispy-house.com")

    expect(storefront).not_to be_valid
    expect(storefront.errors).to be_added(:custom_domain, :taken)
  end

  it "is offered only to companies that sell from a menu" do
    get super_admin_company_path(company)
    expect(response.body).to include(edit_super_admin_company_menu_domain_path(company))

    company.update!(business_type: "distribution")
    get super_admin_company_path(company)
    expect(response.body).not_to include(edit_super_admin_company_menu_domain_path(company))
  end

  it "is not reachable by company users" do
    sign_out(:super_admin_user)
    get edit_super_admin_company_menu_domain_path(company)

    expect(response).not_to have_http_status(:ok)
  end
end
