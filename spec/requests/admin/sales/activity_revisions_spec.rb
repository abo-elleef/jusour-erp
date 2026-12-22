# frozen_string_literal: true

require "rails_helper"

# Reps correct the activities they logged; every change is kept and shown.
RSpec.describe "Activity revisions", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { create(:company, business_type: "distribution") }
  before { Current.company = company }

  let(:rep_role) do
    Role.create!(company: company, name: "Sales rep", key: "rep",
                 permissions: %w[dashboard:view customers:manage leads:view leads:manage])
  end
  let(:rep) { create(:user, company: company, role: "custom", role_id: rep_role.id, name: "Rep Alpha") }
  let(:other_rep) { create(:user, company: company, role: "custom", role_id: rep_role.id, name: "Rep Bravo") }
  let(:owner) { create(:user, :owner, company: company, name: "Owner") }
  let(:customer) { create(:customer, company: company, name: "Alpha Clinic", assigned_user: rep) }
  let(:lead) do
    Lead.create!(company: company, name: "Beta Clinic", phone: "01012345678", source: "referral",
                 assigned_user: rep, created_by: rep)
  end
  let(:day) { Date.current + 5 }
  let!(:activity) { log("Will confirm the order tomorrow") }
  let(:streams) { { "Accept" => "text/vnd.turbo-stream.html", "Turbo-Frame" => "activity-dialog" } }
  let(:frame) { { "Turbo-Frame" => "activity-dialog" } }

  def log(note, on: customer, **attrs)
    list = on.is_a?(Lead) ? on.lead_activities : on.customer_activities
    list.create!({ user: rep, activity_type: "call", note: note, next_follow_up_on: day }.merge(attrs))
  end

  def path(record = activity)
    admin_sales_activity_revision_path(activity_kind: record.is_a?(LeadActivity) ? "lead" : "customer",
                                       activity_id: record.id, locale: "en")
  end

  def correct!(record = activity, **attrs)
    patch path(record), params: { activity: attrs }, headers: streams
  end

  it "saves the correction, stamps it and swaps just that entry" do
    sign_in rep
    happened = activity.reload.occurred_at
    correct!(note: "Will confirm the order after the weekend", activity_type: "meeting",
             occurred_at: "2020-01-01", user_id: owner.id)

    expect(response).to have_http_status(:ok)
    expect(response.media_type).to eq("text/vnd.turbo-stream.html")
    expect(response.body).to include(ActionView::RecordIdentifier.dom_id(activity), "after the weekend", "Edited ")
    expect(activity.reload).to have_attributes(note: "Will confirm the order after the weekend",
      activity_type: "meeting", occurred_at: happened, user_id: rep.id)
    expect(activity.edited_at).to be_present
  end

  it "shows every version down to the original" do
    sign_in rep
    correct!(note: "Will confirm the order after the weekend")
    correct!(activity_type: "whatsapp", next_follow_up_on: (day + 2).iso8601)

    sign_in owner
    get path, headers: frame
    page = Nokogiri::HTML(response.body)
    versions = page.css("[data-testid=activity-history-version]")
    expect(versions.size).to eq(2)
    expect(versions.first.css("del").map(&:text)).to eq(["Call", I18n.l(day, format: :long, locale: :en)])
    expect(versions.last.css("del").text).to eq("tomorrow")
    expect(versions.last.css("ins").text).to eq("after the weekend")
    expect(versions.map(&:text)).to all(include("Rep Alpha"))
    expect(page.at_css("[data-testid=activity-history-original]").text).to include("Will confirm the order tomorrow", "Call")
  end

  it "doesn't count saving the same text as an edit" do
    activity.update_columns(note: "Line one\r\nLine two")
    sign_in rep
    expect { correct!(note: "Line one\nLine two", activity_type: "call", next_follow_up_on: day.iso8601) }
      .not_to change(Audited::Audit.where(auditable_type: "CustomerActivity"), :count)
    expect(activity.reload.edited_at).to be_nil
  end

  it "keeps the form open with the error on a blank note" do
    sign_in rep
    correct!(note: " ")
    expect(response).to have_http_status(:unprocessable_entity)
    expect(response.body).to include('role="alert"', "activity-dialog")
    expect(activity.reload.note).to eq("Will confirm the order tomorrow")
  end

  it "refuses to clear a follow-up date" do
    sign_in rep
    correct!(next_follow_up_on: "")
    expect(response).to have_http_status(:unprocessable_entity)
    expect(activity.reload.next_follow_up_on).to eq(day)
  end

  describe "who may edit" do
    it "is only the author: others read the history but get no pencil" do
      sign_in owner
      correct!(note: "Changed by owner")
      expect(response).to have_http_status(:forbidden)
      get edit_admin_sales_activity_revision_path(activity_kind: "customer", activity_id: activity.id), headers: frame
      expect(response).to have_http_status(:forbidden)
      get path, headers: frame
      expect(response).to have_http_status(:ok)
      get admin_sales_activities_path
      expect(response.body).not_to include('data-testid="activity-edit"')
    end

    it "is a 404 on someone else's customer" do
      sign_in other_rep
      correct!(note: "Nope")
      expect(response).to have_http_status(:not_found)
    end

    it "never covers system entries" do
      entry = log("Ticket", activity_type: "ticket_opened")
      sign_in rep
      correct!(entry, note: "Nope")
      expect(response).to have_http_status(:forbidden)
    end
  end

  describe "the customer's own follow-up" do
    before { sign_in rep }

    it "moves with the latest activity" do
      correct!(next_follow_up_on: (day + 3).iso8601)
      expect(customer.reload.next_follow_up_at).to eq(day + 3)
    end

    it "stays when an older activity is corrected" do
      log("Later call", occurred_at: 1.minute.from_now)
      correct!(next_follow_up_on: (day + 3).iso8601)
      expect(activity.reload.next_follow_up_on).to eq(day + 3)
      expect(customer.reload.next_follow_up_at).to eq(day)
    end

    it "stays when it was changed by hand since" do
      customer.update_column(:next_follow_up_at, day + 10)
      correct!(next_follow_up_on: (day + 3).iso8601)
      expect(customer.reload.next_follow_up_at).to eq(day + 10)
    end
  end

  describe "a lead's activity" do
    before { sign_in rep }

    it "is corrected the same way and moves the lead's follow-up" do
      entry = log("Asked for prices", on: lead)
      correct!(entry, note: "Asked for a visit", next_follow_up_on: (day + 1).iso8601)
      expect(response).to have_http_status(:ok)
      expect(entry.reload).to have_attributes(note: "Asked for a visit", next_follow_up_on: day + 1)
      expect(lead.reload.next_follow_up_at).to eq(day + 1)

      get admin_sales_lead_path(lead, tab: "activity", locale: "en")
      expect(response.body).to include('data-testid="activity-edit"', 'data-testid="activity-edited"', 'data-testid="activity-dialog"')
    end

    it "leaves a closed lead without a follow-up" do
      entry = log("Asked for prices", on: lead)
      lead.update_columns(stage: "lost", lost_reason: "price", next_follow_up_at: nil)
      correct!(entry, note: "Asked for a visit", next_follow_up_on: (day + 1).iso8601)
      expect(entry.reload).to have_attributes(note: "Asked for a visit", next_follow_up_on: day)
      expect(lead.reload.next_follow_up_at).to be_nil
    end
  end

  describe "an at-risk decision" do
    before { sign_in rep }

    it "corrects the lost reason but never the outcome" do
      entry = log(nil, activity_type: "at_risk_decision", outcome: "lost", lost_reason: "price", next_follow_up_on: nil)
      correct!(entry, lost_reason: "competitor", outcome: "paused", activity_type: "call")
      expect(entry.reload).to have_attributes(lost_reason: "competitor", outcome: "lost", activity_type: "at_risk_decision")

      correct!(entry, lost_reason: "other")
      expect(response).to have_http_status(:unprocessable_entity)
    end

    it "keeps the note editable after its date has passed" do
      entry = log("Closed for summer", activity_type: "at_risk_decision", outcome: "paused")
      entry.update_column(:next_follow_up_on, Date.current - 2)
      correct!(entry, note: "Closed for renovation", next_follow_up_on: (Date.current - 2).iso8601)
      expect(entry.reload.note).to eq("Closed for renovation")
      correct!(entry, next_follow_up_on: (Date.current - 1).iso8601)
      expect(response).to have_http_status(:unprocessable_entity)
    end
  end

  it "shows the pencil and the edited time on Sales > Activities and the customer page" do
    sign_in rep
    correct!(note: "Will confirm the order on Sunday")
    [admin_sales_activities_path(locale: "en"), admin_customer_path(customer, tab: "activity", locale: "en")].each do |url|
      get url, headers: url.include?("customers/") ? { "Turbo-Frame" => "customer_tab" } : {}
      expect(response.body).to include('data-testid="activity-edit"', 'data-testid="activity-edited"', 'data-testid="activity-dialog"')
    end
  end

  it "shows a rewritten note whole instead of word by word" do
    expect(Sales::ActivityHistory.diff("He asked for prices", "She wants a refund for boxes"))
      .to eq([[:removed, "He asked for prices"], [:added, "She wants a refund for boxes"]])
  end
end
