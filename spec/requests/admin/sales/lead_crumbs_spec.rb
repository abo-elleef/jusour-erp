# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Admin::Sales lead page breadcrumbs", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { create(:company, business_type: "distribution") }
  let(:owner) { create(:user, :owner, company: company) }
  let(:lead) { create(:lead, company: company, created_by: owner, name: "Cairo Ortho") }

  before do
    Current.company = company
    sign_in owner
  end

  def title_links(path)
    get path
    expect(response).to have_http_status(:ok)
    Nokogiri::HTML(response.body).css("h1 a").map { |a| a["href"] }
  end

  it "leads back to the list, and from the edit page to the lead too" do
    expect(title_links(admin_sales_lead_path(lead))).to eq([admin_sales_leads_path])
    expect(title_links(new_admin_sales_lead_path)).to eq([admin_sales_leads_path])
    expect(title_links(edit_admin_sales_lead_path(lead))).to eq([admin_sales_leads_path, admin_sales_lead_path(lead)])
  end
end
