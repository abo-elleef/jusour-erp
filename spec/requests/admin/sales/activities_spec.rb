# frozen_string_literal: true

require "rails_helper"

# Sales → Activities: every logged contact across customers / leads, by day
# and rep (Bazzar manager's request, 2026-12-10).
RSpec::Matchers.define_negated_matcher :exclude, :include unless RSpec::Matchers.method_defined?(:exclude)

RSpec.describe "Admin::Sales::Activities", type: :request do
  include Devise::Test::IntegrationHelpers
  include ActiveSupport::Testing::TimeHelpers

  let(:company) { create(:company, business_type: "distribution") }
  before { Current.company = company }

  let(:owner) { create(:user, :owner, company: company, name: "Owner") }
  let(:rep_role) do
    Role.create!(company: company, name: "Sales rep", key: "rep",
                 permissions: %w[dashboard:view customers:manage leads:view leads:manage])
  end
  let(:rep_a) { create(:user, company: company, role: "custom", role_id: rep_role.id, name: "Rep Alpha") }
  let(:rep_b) { create(:user, company: company, role: "custom", role_id: rep_role.id, name: "Rep Bravo") }

  let!(:cust_a) { create(:customer, company: company, name: "Dr Amal", phone: "01011112222", assigned_user: rep_a) }
  let!(:cust_b) { create(:customer, company: company, name: "Dr Basel", phone: "01033334444", assigned_user: rep_b) }

  # Sunday 2027-01-03 at noon.
  around { |example| travel_to(Time.zone.local(2027, 1, 3, 12)) { example.run } }

  def contact(customer, user, type: "call", note: "Asked about the new shades", at: Time.current, follow_up: nil)
    customer.customer_activities.create!(user: user, activity_type: type, note: note, occurred_at: at,
                                         next_follow_up_on: follow_up)
  end

  it "lists today's contacts across reps with the follow-up date each one set" do
    contact(cust_a, rep_a, note: "Happy with quality", follow_up: Date.new(2027, 1, 13))
    contact(cust_b, rep_b, type: "whatsapp", note: "Sent price list")
    contact(cust_b, rep_b, note: "Old call", at: 2.days.ago)
    cust_b.customer_activities.create!(activity_type: "ticket_opened", occurred_at: Time.current)
    sign_in owner

    get admin_sales_activities_path(locale: "en")

    expect(response).to have_http_status(:ok)
    page = Nokogiri::HTML(response.body)
    rows = page.css("[data-testid=activity-row]")
    expect(rows.size).to eq(2)
    expect(response.body).to include("Happy with quality", "Sent price list")
    expect(response.body).not_to include("Old call")
    expect(rows.map(&:text).join).to include("in 10 days")
    reps = page.css("[data-testid=activities-rep-row]").map { |r| r.css("td").first.text.strip }
    expect(reps).to contain_exactly("Rep Alpha", "Rep Bravo")
  end

  it "filters by rep, type, search and date range" do
    contact(cust_a, rep_a, note: "Alpha today")
    contact(cust_b, rep_b, type: "meeting", note: "Bravo today")
    contact(cust_b, rep_b, note: "Bravo yesterday", at: 1.day.ago)
    sign_in owner

    get admin_sales_activities_path(rep: rep_b.id, locale: "en")
    expect(response.body).to include("Bravo today").and(exclude("Alpha today"))

    get admin_sales_activities_path(type: "meeting", locale: "en")
    expect(response.body).to include("Bravo today").and(exclude("Alpha today"))

    get admin_sales_activities_path(search: "010 1111", locale: "en")
    expect(response.body).to include("Alpha today").and(exclude("Bravo today"))

    get admin_sales_activities_path(from: "2027-01-02", to: "2027-01-02", locale: "en")
    expect(response.body).to include("Bravo yesterday").and(exclude("Bravo today"))
  end

  it "shows a rep without sales:see_all only the contacts on their own customers" do
    contact(cust_a, rep_a, note: "Alpha today")
    contact(cust_b, rep_b, note: "Bravo today")
    sign_in rep_a

    get admin_sales_activities_path(locale: "en")

    expect(response.body).to include("Alpha today").and(exclude("Bravo today"))
    expect(response.body).not_to include('data-testid="activities-rep"')
  end

  it "splits each rep's waiting follow-ups into in the range and before it, even with no contacts" do
    cust_b.update_column(:next_follow_up_at, Date.current - 1)
    create(:customer, company: company, name: "Dr Today", assigned_user: rep_b, next_follow_up_at: Date.current)
    create(:customer, company: company, name: "Dr Old", assigned_user: rep_b, next_follow_up_at: Date.current - 9)
    create(:customer, company: company, name: "Dr Later", assigned_user: rep_b, next_follow_up_at: Date.current + 2)
    sign_in owner

    # Today: due today vs overdue.
    get admin_sales_activities_path(locale: "en")
    row = Nokogiri::HTML(response.body).css("[data-testid=activities-rep-row]").sole
    expect(row.text).to include("Rep Bravo")
    in_range, before = row.css("td").to_a.last(2)
    expect([in_range.text.strip, before.text.strip]).to eq(%w[1 2])
    expect(before.at_css("a")["href"]).to include("due_overdue=1").and(exclude("due_today"))

    # The last 3 days: today and yesterday fall inside, the 9-day-old one before.
    get admin_sales_activities_path(from: (Date.current - 2).iso8601, to: Date.current.iso8601, locale: "en")
    row = Nokogiri::HTML(response.body).css("[data-testid=activities-rep-row]").sole
    expect(row.css("td").to_a.last(2).map { |td| td.text.strip }).to eq(%w[2 1])

    # A past range leaves out what came due after it.
    get admin_sales_activities_path(from: (Date.current - 1).iso8601, to: (Date.current - 1).iso8601, locale: "en")
    row = Nokogiri::HTML(response.body).css("[data-testid=activities-rep-row]").sole
    expect(row.css("td").to_a.last(2).map { |td| td.text.strip }).to eq(%w[1 1])
  end

  it "lists lead contacts on the Leads switch" do
    lead = create(:lead, created_by: owner, assigned_user: rep_a, name: "Dr Lead")
    create(:lead_activity, lead: lead, user: rep_a, activity_type: "call", note: "Intro call")
    sign_in owner

    get admin_sales_activities_path(kind: "leads", locale: "en")

    expect(response.body).to include("Intro call", "Dr Lead")
  end

  it "is unavailable without leads:view" do
    role = Role.create!(company: company, name: "Clerk", key: "clerk", permissions: %w[dashboard:view customers:manage])
    sign_in create(:user, company: company, role: "custom", role_id: role.id)

    get admin_sales_activities_path
    expect(response).to redirect_to(admin_root_path)
  end

  it "is unavailable to a restaurant" do
    company.update!(business_type: "restaurant", feature_overrides: {})
    sign_in owner

    get admin_sales_activities_path
    expect(response).to redirect_to(admin_root_path)
  end
end
