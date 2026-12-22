# frozen_string_literal: true

require "rails_helper"

# Coaching threads under lead and customer activities: a manager (sales:coach)
# comments on a rep's activity, the rep is told and replies.
RSpec.describe "Activity comments", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { create(:company, business_type: "distribution") }
  before { Current.company = company }

  let(:rep_role) do
    Role.create!(company: company, name: "Sales rep", key: "rep",
                 permissions: %w[dashboard:view customers:manage leads:view leads:manage])
  end
  let(:coach_role) do
    Role.create!(company: company, name: "Sales manager", key: "coach",
                 permissions: %w[dashboard:view customers:manage leads:view leads:manage sales:see_all sales:coach])
  end
  let(:rep_a) { create(:user, company: company, role: "custom", role_id: rep_role.id, name: "Rep Alpha") }
  let(:rep_b) { create(:user, company: company, role: "custom", role_id: rep_role.id, name: "Rep Bravo") }
  let(:coach) { create(:user, company: company, role: "custom", role_id: coach_role.id, name: "Coach") }

  let!(:customer) { create(:customer, company: company, name: "Alpha Clinic", assigned_user: rep_a) }
  let!(:activity) do
    CustomerActivity.create!(customer: customer, user: rep_a, activity_type: "call", note: "Called about prices")
  end
  let(:frame) { { "Turbo-Frame" => ActionView::RecordIdentifier.dom_id(activity, :comments) } }

  def comment!(body, on: activity, kind: "customer", headers: frame)
    post admin_sales_activity_comments_path(activity_kind: kind, activity_id: on.id),
      params: { activity_comment: { body: body } }, headers: headers
  end

  describe "a coach giving feedback" do
    it "posts the comment, answers with the thread frame and notifies the rep" do
      sign_in coach
      expect { comment!("Mention the bulk discount first") }.to change(ActivityComment, :count).by(1)

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("turbo-frame", "Mention the bulk discount first", "Coach")

      note = Notification.where(recipient: rep_a).last
      expect(note.params["message_key"]).to eq("activity_commented")
      expect(note.params.dig("message_params", "excerpt")).to eq("Mention the bulk discount first")
      expect(note.target_path).to eq(
        "/admin/customers/#{customer.id}?tab=activity##{ActionView::RecordIdentifier.dom_id(activity)}"
      )
      expect(Notification.where(recipient: coach)).to be_empty
    end

    it "links the rep's notifications list back to the activity" do
      sign_in coach
      comment!("Mention the bulk discount first")

      sign_in rep_a
      get admin_notifications_path
      # An unread row links through #open, which marks it read and goes on to the activity.
      open_path = open_admin_notification_path(Notification.where(recipient: rep_a).last)
      link = Nokogiri::HTML(response.body).at_css(%(a[href="#{open_path}"]))
      expect(link.text.strip).to eq(I18n.t("notifications.index.view_activity", locale: :ar))

      get open_path
      expect(response).to redirect_to(
        "/admin/customers/#{customer.id}?tab=activity##{ActionView::RecordIdentifier.dom_id(activity)}"
      )
    end

    it "refuses a blank comment and keeps nothing" do
      sign_in coach
      expect { comment!("   ") }.not_to change(ActivityComment, :count)
      expect(response.body).to include('role="alert"')
    end

    it "redirects back to the customer page outside a frame" do
      sign_in coach
      comment!("Good call", headers: {})
      expect(response).to redirect_to(admin_customer_path(customer, tab: "activity"))
    end
  end

  describe "the rep replying" do
    it "cannot start a thread, but can reply once a coach has" do
      sign_in rep_a
      expect { comment!("Me first") }.not_to change(ActivityComment, :count)
      expect(response).to have_http_status(:forbidden)

      activity.comments.create!(user: coach, body: "Try a meeting next time")
      expect { comment!("Will do, booked for Sunday") }.to change(ActivityComment, :count).by(1)

      expect(Notification.where(recipient: coach).last.params.dig("message_params", "by")).to eq("Rep Alpha")
      expect(Notification.where(recipient: rep_a)).to be_empty
    end

    it "keeps another rep's customer out of reach" do
      activity.comments.create!(user: coach, body: "Feedback")
      sign_in rep_b
      comment!("Sneaky")
      expect(response).to have_http_status(:not_found)
    end
  end

  describe "editing and deleting" do
    let!(:comment) { activity.comments.create!(user: coach, body: "Original") }

    it "lets the author edit, marking it edited" do
      sign_in coach
      patch admin_sales_activity_comment_path(comment, activity_kind: "customer", activity_id: activity.id),
        params: { activity_comment: { body: "Reworded" } }, headers: frame
      expect(comment.reload.body).to eq("Reworded")
      expect(comment).to be_edited
      expect(response.body).to include("Reworded")
    end

    it "lets the author delete but nobody else" do
      sign_in rep_a
      delete admin_sales_activity_comment_path(comment, activity_kind: "customer", activity_id: activity.id), headers: frame
      expect(response).to have_http_status(:forbidden)
      expect(ActivityComment.exists?(comment.id)).to be(true)

      sign_in coach
      delete admin_sales_activity_comment_path(comment, activity_kind: "customer", activity_id: activity.id), headers: frame
      expect(ActivityComment.exists?(comment.id)).to be(false)
    end
  end

  describe "on a lead activity" do
    let!(:lead) { create(:lead, company: company, assigned_user: rep_a, created_by: rep_a) }
    let!(:lead_activity) { LeadActivity.create!(lead: lead, user: rep_a, activity_type: "meeting", note: "Demo") }

    it "threads on the lead page and links the notification there" do
      sign_in coach
      comment!("Nice demo", on: lead_activity, kind: "lead", headers: {})
      expect(response).to redirect_to(admin_sales_lead_path(lead, tab: "activity"))

      get admin_sales_lead_path(lead, tab: "activity")
      expect(response.body).to include("Nice demo", ActionView::RecordIdentifier.dom_id(lead_activity, :comments))
      expect(Notification.where(recipient: rep_a).last.target_path).to start_with("/admin/sales/leads/#{lead.id}?tab=activity#")
    end

    it "shows a coach the feedback link, and a rep none until a thread exists" do
      sign_in rep_a
      get admin_sales_lead_path(lead, tab: "activity")
      expect(response.body).not_to include('data-testid="activity-comment-toggle"')

      sign_in coach
      get admin_sales_lead_path(lead, tab: "activity")
      expect(response.body).to include('data-testid="activity-comment-toggle"')
    end
  end

  it "is unavailable to a restaurant" do
    restaurant = create(:company, business_type: "restaurant")
    Current.company = restaurant
    owner = create(:user, :owner, company: restaurant)
    sign_in owner
    post admin_sales_activity_comments_path(activity_kind: "customer", activity_id: activity.id),
      params: { activity_comment: { body: "x" } }
    expect(response).to redirect_to(admin_root_path)
  end
end
