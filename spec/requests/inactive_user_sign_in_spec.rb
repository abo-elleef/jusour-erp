# frozen_string_literal: true

require "rails_helper"

# A deactivated user loses their login: they cannot sign in, and a session they
# already had ends on their next request. Activate gives the login back.
RSpec.describe "Deactivated user sign-in", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { create(:company) }
  let(:password) { "secret-pass-123" }
  let(:user) { create(:user, :manager, company: company, password: password, password_confirmation: password) }

  before { Current.company = company }
  after { Current.company = nil }

  def sign_in_with_form
    post user_session_path, params: { user: { email: user.email, password: password } }
  end

  it "lets an active user sign in" do
    sign_in_with_form
    expect(response).to redirect_to(root_path).or redirect_to(admin_root_path)
    expect(controller.current_user).to eq(user)
  end

  it "refuses a deactivated user with a clear message" do
    user.deactivate!
    sign_in_with_form

    follow_redirect! while response.redirect?
    expect(response.body).to include(I18n.t("devise.failure.deactivated"))
    get admin_root_path
    expect(response).to redirect_to(new_user_session_path)
  end

  it "signs out a user who is deactivated while signed in" do
    sign_in user
    get edit_account_password_path
    expect(response).to have_http_status(:ok)

    user.deactivate!
    get edit_account_password_path
    expect(response).to redirect_to(new_user_session_path)
  end

  it "gives the login back on activate" do
    user.deactivate!
    user.activate!
    sign_in_with_form
    expect(controller.current_user).to eq(user)
  end
end
