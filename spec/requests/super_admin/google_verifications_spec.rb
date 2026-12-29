# frozen_string_literal: true

require "rails_helper"

RSpec.describe "SuperAdmin Google verification", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { create(:company) }
  let(:code) { "rXOxyZounnZasA8Z7oaD3c14JdjS9aKSWvsR1EbUSIQ" }
  let!(:super_admin) do
    SuperAdminUser.create!(name: "Root", email: "root@example.com",
      password: "password123", password_confirmation: "password123")
  end

  before { sign_in(super_admin, scope: :super_admin_user) }

  def save_tag(value)
    patch super_admin_company_google_verification_path(company), params: { company: { google_site_verification: value } }
  end

  it "keeps the code from a whole pasted tag or from the code alone, and clears it" do
    get edit_super_admin_company_google_verification_path(company)
    expect(response).to have_http_status(:ok)

    [%(<meta name="google-site-verification" content="#{code}" />), " #{code} ",
     "<meta content='#{code}' name='google-site-verification'>"].each do |pasted|
      company.update!(google_site_verification: nil)
      save_tag(pasted)
      expect(response).to redirect_to(super_admin_company_path(company))
      expect(company.reload.google_site_verification).to eq(code), pasted
    end

    get super_admin_company_path(company)
    expect(response.body).to include(code)

    save_tag("")
    expect(company.reload.google_site_verification).to be_nil
  end

  it "refuses anything that is not Google's code" do
    ["google123.html", "<script>alert(1)</script>", '<meta name="google-site-verification">',
     %(<meta content="#{code}&quot;><script>">)].each do |bad|
      save_tag(bad)
      expect(response).to have_http_status(:unprocessable_content), bad
      expect(company.reload.google_site_verification).to be_nil
    end
  end

  it "is offered for a menu and for a website" do
    [company, create(:company, business_type: "distribution")].each do |client|
      get super_admin_company_path(client)
      expect(response.body).to include(edit_super_admin_company_google_verification_path(client))
    end
  end

  it "is not reachable by company users" do
    sign_out(:super_admin_user)
    get edit_super_admin_company_google_verification_path(company)
    expect(response).not_to have_http_status(:ok)
  end
end
