# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Admin::Users::Retirements", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { create(:company, business_type: "distribution") }
  let(:owner) { create(:user, :owner, company: company) }
  let(:rep) { create(:user, company: company, name: "Old Rep") }
  let(:successor) { create(:user, company: company, name: "New Rep") }

  before do
    Current.company = company
    sign_in owner
  end

  it "shows what will move and retires on submit" do
    customer = create(:customer, company: company, assigned_user: rep)

    get new_admin_user_retirement_path(rep)
    expect(response).to have_http_status(:ok)
    expect(response.body).to include(I18n.t("staff.retirement.handovers.customers.label"))

    post admin_user_retirement_path(rep), params: { successor_id: successor.id, retired_on: Date.current.iso8601 }

    expect(response).to redirect_to(admin_user_path(rep))
    expect(customer.reload.assigned_user).to eq(successor)
    expect(rep.reload).to be_retired

    follow_redirect!
    expect(response.body).to include('data-testid="retired-banner"')
  end

  it "re-renders with an error when no successor is picked" do
    post admin_user_retirement_path(rep), params: { successor_id: "" }

    expect(response).to have_http_status(:unprocessable_entity)
    expect(response.body).to include(I18n.t("staff.retirement.errors.successor_required"))
    expect(rep.reload).to be_active
  end

  it "lets a plain deactivate keep the work with them" do
    customer = create(:customer, company: company, assigned_user: rep)

    delete admin_user_path(rep)

    expect(rep.reload).not_to be_active
    expect(rep).not_to be_retired
    expect(customer.reload.assigned_user).to eq(rep)
  end

  it "still deactivates someone with nothing assigned" do
    delete admin_user_path(rep)

    expect(rep.reload).not_to be_active
  end

  it "is not offered to a restaurant" do
    company.update!(business_type: "restaurant")

    get new_admin_user_retirement_path(rep)

    expect(response).not_to have_http_status(:ok)
    get admin_user_path(rep)
    expect(response.body).not_to include(new_admin_user_retirement_path(rep))
  end

  it "is owner-only" do
    sign_in create(:user, :manager, company: company)

    post admin_user_retirement_path(rep), params: { successor_id: successor.id }

    expect(rep.reload).to be_active
  end
end
