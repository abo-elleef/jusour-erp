# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Leads list filters", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { create(:company, business_type: "distribution") }
  let(:owner) { create(:user, :owner, company: company) }
  let(:rep) { create(:user, company: company, name: "Rep Sara") }

  before do
    Current.company = company
    sign_in owner
    create(:lead, created_by: owner, name: "Giza Implants", phone: "0101 234 5678")
    create(:lead, created_by: owner, assigned_user: rep, name: "Cairo Ortho", phone: "01099990000",
      email: "ortho@example.com", stage: "contacted")
    create(:lead, created_by: owner, name: "Alex Smile", phone: "01055550000", stage: "lost", lost_reason: "price")
  end

  def names
    Nokogiri::HTML(response.body).css("tbody td:first-child a").map(&:text)
  end

  it "searches by name, email or phone, ignoring spaces in the stored number" do
    get admin_sales_leads_path(search: "giza")
    expect(names).to eq(["Giza Implants"])

    get admin_sales_leads_path(search: "ortho@")
    expect(names).to eq(["Cairo Ortho"])

    get admin_sales_leads_path(search: "01012345")
    expect(names).to eq(["Giza Implants"])
  end

  it "filters by stage from a select whose options carry the counts" do
    get admin_sales_leads_path(stage: "contacted")
    expect(names).to eq(["Cairo Ortho"])

    options = Nokogiri::HTML(response.body).css("select#stage option").map(&:text)
    expect(options).to include("#{I18n.t('sales.leads.filters.all_stages')} (3)")
    expect(options).to include("#{I18n.t('sales.leads.stages.lost')} (1)")
    expect(Nokogiri::HTML(response.body).at_css("select#stage option[selected]")["value"]).to eq("contacted")
  end

  it "combines search, stage and rep in one row" do
    get admin_sales_leads_path(search: "o", assigned_user_id: rep.id)
    expect(names).to eq(["Cairo Ortho"])
    form = Nokogiri::HTML(response.body).at_css('[data-testid="leads-filters"]')
    expect(form.at_css("input#search")["value"]).to eq("o")
    expect(form.at_css("select#assigned_user_id option[selected]")["value"]).to eq(rep.id)
  end
end
