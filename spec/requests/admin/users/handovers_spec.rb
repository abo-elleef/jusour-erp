# frozen_string_literal: true

require "rails_helper"

# A deactivated (not retired) user keeps their customers; the page flags it
# and the owner moves the work to an active colleague without retiring them.
RSpec.describe "Admin::Users::Handovers", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { create(:company, business_type: "distribution") }
  let(:owner) { create(:user, :owner, company: company) }
  let(:rep) { create(:user, company: company, name: "Old Rep") }
  let(:successor) { create(:user, company: company, name: "New Rep") }

  before do
    Current.company = company
    sign_in owner
  end

  after { Current.company = nil }

  it "flags held work on the page and the list, and moves it without retiring" do
    customer = create(:customer, company: company, assigned_user: rep)
    rep.deactivate!

    get admin_user_path(rep)
    expect(response.body).to include('data-testid="held-work-banner"')
    expect(response.body).to include(new_admin_user_handover_path(rep))

    get admin_users_path(q: { active_eq: false })
    expect(response.body).to include('data-testid="held-work-chip"')

    get new_admin_user_handover_path(rep)
    expect(response).to have_http_status(:ok)

    post admin_user_handover_path(rep), params: { successor_id: successor.id }

    expect(response).to redirect_to(admin_user_path(rep))
    expect(customer.reload.assigned_user).to eq(successor)
    expect(customer.customer_activities.last.note).to include("Old Rep")
    expect(rep.reload).not_to be_active
    expect(rep).not_to be_retired
    expect(Notification.where(recipient: successor).last.params["message_key"]).to eq("staff_work_moved_to_you")

    follow_redirect!
    expect(response.body).not_to include('data-testid="held-work-banner"')
  end

  it "shows no banner for a deactivated user with nothing assigned" do
    rep.deactivate!

    get admin_user_path(rep)
    expect(response.body).not_to include('data-testid="held-work-banner"')
  end

  it "is not for an active user (they are retired instead)" do
    create(:customer, company: company, assigned_user: rep)

    get new_admin_user_handover_path(rep)
    expect(response).not_to have_http_status(:ok)
  end

  it "needs a successor" do
    create(:customer, company: company, assigned_user: rep)
    rep.deactivate!

    post admin_user_handover_path(rep), params: { successor_id: "" }

    expect(response).to have_http_status(:unprocessable_entity)
    expect(response.body).to include(I18n.t("staff.retirement.errors.successor_required"))
  end

  it "is owner-only" do
    customer = create(:customer, company: company, assigned_user: rep)
    rep.deactivate!
    sign_in create(:user, :manager, company: company)

    post admin_user_handover_path(rep), params: { successor_id: successor.id }

    expect(customer.reload.assigned_user).to eq(rep)
  end
end
