# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Scheduled email opt-out", type: :request do
  let(:owner) { create(:user, :owner) }
  let(:token) { owner.signed_id(purpose: :menu_trends_digest) }

  it "shows a button rather than acting on the link alone" do
    get email_subscription_path(kind: "menu-trends", token: token)

    expect(response).to have_http_status(:ok)
    expect(response.body).to include('data-testid="email-subscription"')
    expect(owner.reload.menu_trends_digest).to be(true)
  end

  it "turns the email off and back on, signed out" do
    patch email_subscription_path(kind: "menu-trends", token: token), params: { subscribed: "0" }
    expect(owner.reload.menu_trends_digest).to be(false)
    expect(response).to redirect_to(email_subscription_path(kind: "menu-trends", token: token))

    patch email_subscription_path(kind: "menu-trends", token: token), params: { subscribed: "1" }
    expect(owner.reload.menu_trends_digest).to be(true)
  end

  it "keeps each email's choice separate" do
    day_token = owner.signed_id(purpose: :day_summary_email)
    patch email_subscription_path(kind: "day-summary", token: day_token), params: { subscribed: "0" }

    expect(owner.reload.day_summary_email).to be(false)
    expect(owner.menu_trends_digest).to be(true)
  end

  it "does not accept one email's token for another" do
    get email_subscription_path(kind: "day-summary", token: token)

    expect(response).to have_http_status(:not_found)
  end

  it "rejects a token made for anything else" do
    get email_subscription_path(kind: "menu-trends", token: owner.signed_id(purpose: :something_else))

    expect(response).to have_http_status(:not_found)
  end
end
