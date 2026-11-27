# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Menu trends email opt-out", type: :request do
  let(:owner) { create(:user, :owner) }
  let(:token) { owner.signed_id(purpose: :menu_trends_digest) }

  it "shows a button rather than acting on the link alone" do
    get menu_trends_digest_subscription_path(token: token)

    expect(response).to have_http_status(:ok)
    expect(response.body).to include('data-testid="menu-trends-digest-subscription"')
    expect(owner.reload.menu_trends_digest).to be(true)
  end

  it "turns the email off and back on, signed out" do
    patch menu_trends_digest_subscription_path(token: token), params: { subscribed: "0" }
    expect(owner.reload.menu_trends_digest).to be(false)
    expect(response).to redirect_to(menu_trends_digest_subscription_path(token: token))

    patch menu_trends_digest_subscription_path(token: token), params: { subscribed: "1" }
    expect(owner.reload.menu_trends_digest).to be(true)
  end

  it "rejects a token made for anything else" do
    get menu_trends_digest_subscription_path(token: owner.signed_id(purpose: :something_else))

    expect(response).to have_http_status(:not_found)
  end
end
