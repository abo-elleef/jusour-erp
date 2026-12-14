# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Customer follow-ups (admin)", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { create(:company, business_type: "distribution") }
  before { Current.company = company }

  let(:rep_role) do
    Role.create!(company: company, name: "Sales rep", key: "rep",
                 permissions: %w[dashboard:view customers:manage leads:view leads:manage])
  end
  let(:owner) { create(:user, :owner, company: company) }
  let(:rep_a) { create(:user, company: company, role: "custom", role_id: rep_role.id, name: "Rep Alpha") }
  let(:rep_b) { create(:user, company: company, role: "custom", role_id: rep_role.id, name: "Rep Bravo") }

  let!(:due_a) { create(:customer, company: company, name: "Due Alpha", assigned_user: rep_a, next_follow_up_at: Date.current - 1) }
  let!(:later_a) { create(:customer, company: company, name: "Later Alpha", assigned_user: rep_a, next_follow_up_at: Date.current + 5) }
  let!(:due_b) { create(:customer, company: company, name: "Due Bravo", assigned_user: rep_b, next_follow_up_at: Date.current) }

  describe "customer list" do
    it "shows the next follow-up column and filters a rep to their own due customers" do
      sign_in rep_a
      get admin_customers_path(due_only: 1)

      expect(response.body).to include(I18n.t("customers.follow_up.label"))
      expect(response.body).to include("Due Alpha")
      expect(response.body).not_to include("Later Alpha")
      expect(response.body).not_to include("Due Bravo")
    end

    it "has switches beside the title that keep the active search" do
      sign_in rep_a
      get admin_customers_path(q: { name_or_email_or_phone_or_phone_secondary_or_legacy_code_cont: "Alpha" })

      toggle = Nokogiri::HTML(response.body).at_css('[data-testid="customers-due-overdue"]')
      expect(toggle["aria-checked"]).to eq("false")
      expect(CGI.unescape(toggle["href"])).to include("due_overdue=1").and include("Alpha")

      get toggle["href"]
      toggle = Nokogiri::HTML(response.body).at_css('[data-testid="customers-due-overdue"]')
      expect(toggle["aria-checked"]).to eq("true")
      expect(toggle["href"]).not_to include("due_overdue")
      # Searching again keeps the switch on.
      expect(response.body).to include('name="due_overdue"')
    end

    it "counts and filters today and overdue on separate switches" do
      sign_in owner
      get admin_customers_path

      html = Nokogiri::HTML(response.body)
      expect(html.at_css('[data-testid="customers-due-today"]').text).to include("1")
      expect(html.at_css('[data-testid="customers-due-overdue"]').text).to include("1")

      get admin_customers_path(due_today: 1)
      expect(response.body).to include("Due Bravo")
      expect(response.body).not_to include("Due Alpha")

      get admin_customers_path(due_overdue: 1)
      expect(response.body).to include("Due Alpha")
      expect(response.body).not_to include("Due Bravo")

      get admin_customers_path(due_today: 1, due_overdue: 1)
      expect(response.body).to include("Due Alpha").and include("Due Bravo")
      expect(response.body).not_to include("Later Alpha")
    end

    it "sorts by next follow-up, customers without one last" do
      create(:customer, company: company, name: "No Date", assigned_user: rep_a)
      sign_in owner
      get admin_customers_path(sort: "next_follow_up_at", dir: "asc")

      body = response.body
      expect(body.index("Due Alpha")).to be < body.index("Due Bravo")
      expect(body.index("Due Bravo")).to be < body.index("Later Alpha")
      expect(body.index("Later Alpha")).to be < body.index("No Date")
    end

    it "renders a phone card per customer with its rep and follow-up date" do
      sign_in owner
      get admin_customers_path(sort: "name", dir: "asc")

      cards = Nokogiri::HTML(response.body).css('[data-testid="customers-cards"] li')
      expect(cards.size).to eq(3)
      due = cards.find { |li| li.text.include?("Due Alpha") }
      expect(due.text).to include("Rep Alpha").and include(I18n.t("customers.follow_up.overdue"))
      expect(due.at_css("a")["href"]).to eq(admin_customer_path(due_a))
    end

    it "is not shown for a restaurant" do
      company.update!(business_type: "restaurant", feature_overrides: {})
      sign_in owner
      get admin_customers_path
      expect(response.body).not_to include('data-testid="customers-due-today"')
    end
  end

  describe "logging a contact" do
    it "pre-fills the cadence date and moves the customer to the date picked" do
      sign_in rep_a
      get admin_customer_path(due_a, tab: "activity"), headers: { "Turbo-Frame" => "customer_tab" }
      expect(response.body).to include(%(value="#{Customer.next_follow_up_date_after(Date.current).iso8601}"))

      post admin_customer_customer_activities_path(due_a),
        params: { customer_activity: { activity_type: "call", note: "Ordering next week",
                                       next_follow_up_on: (Date.current + 7).iso8601 } }
      expect(due_a.reload.next_follow_up_at).to eq(Date.current + 7)
    end
  end

  it "lets the date be edited on the customer form" do
    sign_in owner
    patch admin_customer_path(due_a), params: { customer: { next_follow_up_at: (Date.current + 10).iso8601 } }
    expect(due_a.reload.next_follow_up_at).to eq(Date.current + 10)
  end

  it "saves the customer cadence in settings, blank meaning off" do
    sign_in owner
    patch admin_settings_path, params: { customer_follow_up_every_days: "٤٥" }
    expect(CompanySetting.find_by!(company: company).customer_follow_up_every_days).to eq(45)
    patch admin_settings_path, params: { customer_follow_up_every_days: "" }
    expect(CompanySetting.find_by!(company: company).customer_follow_up_every_days).to eq(0)
  end
end
