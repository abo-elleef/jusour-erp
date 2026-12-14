# frozen_string_literal: true

require "rails_helper"

# Customers > At risk: who has worked on which client. A contact after the last
# purchase moves a client to In progress; a decision to Decided, or out of the
# list to Confirmed lost, which management reads on its own tab.
RSpec.describe "Customers > At risk work tracking", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { create(:company, business_type: "distribution") }
  before { Current.company = company }
  let(:owner) { create(:user, :owner, company: company, name: "Owner") }
  let(:rep_role) do
    Role.create!(company: company, name: "Sales rep", key: "rep",
                 permissions: %w[dashboard:view customers:manage leads:view leads:manage])
  end
  let(:rep) { create(:user, company: company, role: "custom", role_id: rep_role.id, name: "Rep Alpha") }
  let(:other_rep) { create(:user, company: company, role: "custom", role_id: rep_role.id, name: "Rep Bravo") }

  let(:location) { create(:location, company: company) }
  let(:category) { create(:ingredient_category, company: company) }
  let(:item) { create(:ingredient, company: company, ingredient_category: category, name: "Kit", unit: "pieces") }

  # Bought every 10 days, then nothing for ~80 days: at risk under the defaults.
  def regular_buyer(name, assigned_user:, days_ago: [110, 100, 90, 80])
    customer = create(:customer, company: company, name: name, customer_type: "commercial", assigned_user: assigned_user)
    days_ago.each { |days| invoice!(customer, Date.current - days) }
    customer
  end

  def invoice!(customer, date)
    inv = CustomerInvoice.new(company: company, customer: customer, user: owner, salesperson: owner,
      location: location, invoice_date: date)
    inv.customer_invoice_lines.build(ingredient: item, quantity: 1, unit: item.unit, unit_price_cents: 1_000)
    inv.save!
    inv.update_columns(status: "historical")
  end

  let!(:alpha) { regular_buyer("Alpha Clinic", assigned_user: rep) }
  let!(:bravo) { regular_buyer("Bravo Clinic", assigned_user: rep) }
  let!(:charlie) { regular_buyer("Charlie Clinic", assigned_user: other_rep) }

  def contact!(customer, at: 1.day.ago, user: rep)
    customer.customer_activities.create!(activity_type: "call", note: "Called", user: user, occurred_at: at)
  end

  def decide!(customer, outcome:, reason: nil, date: nil, at: Time.current, user: rep, note: nil)
    customer.customer_activities.create!(activity_type: CustomerActivity::DECISION_TYPE, outcome: outcome,
      lost_reason: reason, next_follow_up_on: date, note: note, user: user, occurred_at: at)
  end

  def tab(name, user: owner, **params)
    sign_in user
    get admin_customers_at_risk_path(locale: "en", state: name, **params)
    response.body
  end

  def tbody(html) = html[/<tbody.*<\/tbody>/m].to_s

  describe "states" do
    it "puts an untouched client under Not contacted, a contacted one under In progress" do
      contact!(alpha)

      expect(tbody(tab("not_contacted"))).to include("Bravo Clinic").and include("Charlie Clinic")
      expect(tbody(tab("not_contacted"))).not_to include("Alpha Clinic")
      expect(tbody(tab("in_progress"))).to include("Alpha Clinic")
      expect(tbody(tab("in_progress"))).not_to include("Bravo Clinic")
    end

    it "ignores contacts from before the last purchase" do
      contact!(alpha, at: 85.days.ago)

      expect(tbody(tab("not_contacted"))).to include("Alpha Clinic")
    end

    it "shows who made the last contact" do
      contact!(alpha)

      expect(tbody(tab(nil))).to include("Rep Alpha")
    end

    it "moves a client with a will-order-again decision to Decided, with the date as the follow-up" do
      decide!(alpha, outcome: "will_order_again", date: Date.current + 20)

      html = tbody(tab("decided"))
      expect(html).to include("Alpha Clinic", "Will order again")
      expect(alpha.reload.next_follow_up_at).to eq(Date.current + 20)
    end

    it "takes a lost client out of All and into Confirmed lost, with the reason and who decided" do
      decide!(alpha, outcome: "lost", reason: "competitor", note: "Moved to X")

      expect(tbody(tab(nil))).not_to include("Alpha Clinic")
      lost = tbody(tab("lost"))
      expect(lost).to include("Alpha Clinic", "Went to a competitor", "Moved to X", "Rep Alpha")
    end

    it "counts each tab" do
      contact!(alpha)
      decide!(bravo, outcome: "lost", reason: "price")

      html = tab(nil)
      nav = html[/data-testid="at-risk-tabs".*?<\/nav>/m]
      expect(nav).to match(/All\s*<span[^>]*>2</)
      expect(nav).to match(/Not contacted\s*<span[^>]*>1</)
      expect(nav).to match(/In progress\s*<span[^>]*>1</)
      expect(nav).to match(/Confirmed lost\s*<span[^>]*>1</)
    end

    it "keeps a lost client on Confirmed lost after the at-risk rule stops picking them up" do
      decide!(alpha, outcome: "lost", reason: "closed_down")

      expect(tbody(tab("lost", within: "3"))).to include("Alpha Clinic")
    end

    it "makes a lost client normal again once they buy" do
      decide!(alpha, outcome: "lost", reason: "price", at: 5.days.ago)
      invoice!(alpha, Date.current - 2)

      expect(tbody(tab("lost"))).not_to include("Alpha Clinic")
    end

    it "filters Confirmed lost by reason" do
      decide!(alpha, outcome: "lost", reason: "price")
      decide!(bravo, outcome: "lost", reason: "competitor")

      html = tbody(tab("lost", reason: "price"))
      expect(html).to include("Alpha Clinic")
      expect(html).not_to include("Bravo Clinic")
    end

    it "shows a rep only their own lost clients" do
      decide!(alpha, outcome: "lost", reason: "price")
      decide!(charlie, outcome: "lost", reason: "price", user: other_rep)

      html = tbody(tab("lost", user: rep))
      expect(html).to include("Alpha Clinic")
      expect(html).not_to include("Charlie Clinic")
    end
  end

  describe "by salesperson" do
    it "counts each rep's clients in each state, for managers only" do
      contact!(alpha)
      decide!(charlie, outcome: "lost", reason: "price", user: other_rep)

      html = tab("by_rep")
      rows = html.scan(/<tr[^>]*at-risk-rep-row.*?<\/tr>/m)
      alpha_row = rows.find { |r| r.include?("Rep Alpha") }
      bravo_row = rows.find { |r| r.include?("Rep Bravo") }
      expect(alpha_row.scan(/>(\d+)</).flatten).to eq(%w[1 1 0 0])
      expect(bravo_row.scan(/>(\d+)</).flatten).to eq(%w[0 0 0 1])
      expect(alpha_row).to include(admin_customers_at_risk_path(lost_after: 3, within: 6, assigned_user_id: rep.id,
                                                                state: "not_contacted").gsub("&", "&amp;"))

      expect(tab("by_rep", user: rep)).not_to include("at-risk-rep-row")
    end
  end

  describe "recording from the list" do
    let(:back) { admin_customers_at_risk_path(state: "not_contacted") }

    it "logs a contact and returns to the list" do
      sign_in rep
      post admin_customer_customer_activities_path(alpha),
        params: { return_to: back, customer_activity: { activity_type: "whatsapp", note: "Sent prices" } }

      expect(response).to redirect_to(back)
      expect(alpha.customer_activities.last).to have_attributes(activity_type: "whatsapp", user: rep)
    end

    it "records a lost decision and clears the follow-up" do
      alpha.update_column(:next_follow_up_at, Date.current)
      sign_in rep
      post admin_customer_customer_activities_path(alpha),
        params: { return_to: back, customer_activity: { activity_type: "at_risk_decision", outcome: "lost",
                                                        lost_reason: "price", next_follow_up_on: Date.current + 3 } }

      expect(response).to redirect_to(back)
      expect(alpha.customer_activities.last).to have_attributes(outcome: "lost", lost_reason: "price",
                                                                next_follow_up_on: nil)
      expect(alpha.reload.next_follow_up_at).to be_nil
    end

    it "refuses a lost decision without a reason" do
      sign_in rep
      expect do
        post admin_customer_customer_activities_path(alpha),
          params: { return_to: back, customer_activity: { activity_type: "at_risk_decision", outcome: "lost" } }
      end.not_to change(CustomerActivity, :count)
      expect(flash[:alert]).to be_present
    end

    it "ignores a return_to that is not the at-risk page" do
      sign_in rep
      post admin_customer_customer_activities_path(alpha),
        params: { return_to: "https://evil.example/x", customer_activity: { activity_type: "call", note: "x" } }

      expect(response).to redirect_to(admin_customer_path(alpha, tab: "activity"))
    end

    it "refuses a rep's decision on someone else's client" do
      sign_in rep
      post admin_customer_customer_activities_path(charlie),
        params: { customer_activity: { activity_type: "at_risk_decision", outcome: "lost", lost_reason: "price" } }

      expect(response).to have_http_status(:not_found)
      expect(charlie.customer_activities.count).to eq(0)
    end

    it "shows the row icons only to users who can log contacts" do
      expect(tab(nil, user: rep)).to include("at-risk-decide")
      viewer_role = Role.create!(company: company, name: "Viewer", key: "viewer",
                                 permissions: %w[dashboard:view customers:manage sales:see_all])
      viewer = create(:user, company: company, role: "custom", role_id: viewer_role.id)
      expect(tab(nil, user: viewer)).not_to include("at-risk-decide")
    end
  end

  describe "customer page" do
    it "shows the Confirmed lost badge and the decision on the timeline" do
      decide!(alpha, outcome: "lost", reason: "not_responding")
      sign_in owner

      get admin_customer_path(alpha, locale: "en")
      expect(response.body).to include("Confirmed lost: Not responding")

      get admin_customer_path(alpha, tab: "activity", locale: "en"), headers: { "Turbo-Frame" => "customer_tab" }
      expect(response.body).to include("At-risk decision", "Confirmed lost")
    end

    it "drops the badge once the client buys again" do
      decide!(alpha, outcome: "lost", reason: "price", at: 5.days.ago)
      invoice!(alpha, Date.current - 1)
      sign_in owner

      get admin_customer_path(alpha, locale: "en")
      expect(response.body).not_to include("customer-lost-badge")
    end
  end
end
