# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Lead follow-up cadence (admin)", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { create(:company, business_type: "distribution") }
  let(:owner) { create(:user, :owner, company: company) }

  before do
    Current.company = company
    sign_in owner
  end

  it "saves both settings, blank meaning off, and accepts Arabic digits" do
    patch admin_settings_path, params: { lead_first_follow_up_days: "٢", lead_follow_up_every_days: "" }

    row = CompanySetting.find_by!(company: company)
    expect(row.lead_first_follow_up_days).to eq(2)
    expect(row.lead_follow_up_every_days).to eq(0)
  end

  it "shows the settings for a company with leads" do
    get admin_settings_path
    expect(response.body).to include('data-testid="settings-lead-follow-ups"')
  end

  it "hides the settings for a restaurant" do
    company.update!(business_type: "restaurant", feature_overrides: {})
    get admin_settings_path
    expect(response.body).not_to include('data-testid="settings-lead-follow-ups"')
  end

  it "pre-fills the new lead form with today + first-follow-up days" do
    Setting.set("lead_first_follow_up_days", 2)
    get new_admin_sales_lead_path
    expect(response.body).to include(%(value="#{(Date.current + 2).iso8601}"))
  end

  describe "logging an activity" do
    let(:lead) { create(:lead, created_by: owner, next_follow_up_at: Date.current - 1) }

    it "pre-fills the next follow-up on the log form" do
      get admin_sales_lead_path(lead, tab: "activity")
      expect(response.body).to include(%(value="#{(Date.current + 3).iso8601}"))
    end

    it "moves the lead's date to the cadence when the field is blank" do
      post admin_sales_lead_lead_activities_path(lead),
        params: { lead_activity: { activity_type: "call", note: "Called", next_follow_up_on: "" } }
      expect(lead.reload.next_follow_up_at).to eq(Date.current + 3)
    end

    it "keeps the date the rep picked" do
      post admin_sales_lead_lead_activities_path(lead),
        params: { lead_activity: { activity_type: "call", note: "Called", next_follow_up_on: (Date.current + 9).iso8601 } }
      expect(lead.reload.next_follow_up_at).to eq(Date.current + 9)
    end
  end

  it "filters the list to open leads that are due" do
    due = create(:lead, created_by: owner, name: "Due Pharmacy", next_follow_up_at: Date.current)
    create(:lead, created_by: owner, name: "Lost Pharmacy", next_follow_up_at: Date.current,
      stage: "lost", lost_reason: "price")
    create(:lead, created_by: owner, name: "Later Pharmacy", next_follow_up_at: Date.current + 4)

    get admin_sales_leads_path(due_only: 1)
    expect(response.body).to include(due.name)
    expect(response.body).not_to include("Lost Pharmacy")
    expect(response.body).not_to include("Later Pharmacy")
  end

  it "has today and overdue switches that filter on their own and keep the stage and rep filters" do
    create(:lead, created_by: owner, assigned_user: owner, name: "Today Pharmacy", next_follow_up_at: Date.current)
    create(:lead, created_by: owner, assigned_user: owner, name: "Old Pharmacy", next_follow_up_at: Date.current - 2)
    get admin_sales_leads_path(stage: "new", assigned_user_id: owner.id)

    html = Nokogiri::HTML(response.body)
    today = html.at_css('[data-testid="leads-due-today"]')
    expect(today["aria-checked"]).to eq("false")
    expect(today.text).to include("1")
    expect(html.at_css('[data-testid="leads-due-overdue"]').text).to include("1")
    expect(today["href"]).to include("due_today=1").and include("stage=new").and include(owner.id)
    expect(today["href"]).not_to include("due_overdue")

    get today["href"]
    expect(response.body).to include("Today Pharmacy")
    expect(response.body).not_to include("Old Pharmacy")
    html = Nokogiri::HTML(response.body)
    expect(html.at_css('[data-testid="leads-due-today"]')["aria-checked"]).to eq("true")
    overdue = html.at_css('[data-testid="leads-due-overdue"]')
    expect(overdue["href"]).to include("due_today=1").and include("due_overdue=1")

    get admin_sales_leads_path(stage: "new", assigned_user_id: owner.id, due_overdue: 1)
    expect(response.body).to include("Old Pharmacy")
    expect(response.body).not_to include("Today Pharmacy")
  end

  it "treats the old due_only link as both switches on" do
    get admin_sales_leads_path(due_only: 1)
    html = Nokogiri::HTML(response.body)
    expect(html.at_css('[data-testid="leads-due-today"]')["aria-checked"]).to eq("true")
    expect(html.at_css('[data-testid="leads-due-overdue"]')["aria-checked"]).to eq("true")
    href = html.at_css('[data-testid="leads-due-today"]')["href"]
    expect(href).to include("due_overdue=1")
    expect(href).not_to include("due_only")
  end
end
