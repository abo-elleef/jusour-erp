# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Admin::PushSubscriptions", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { create(:company) }
  let(:owner) { create(:user, :owner, company: company) }
  let(:endpoint) { "https://fcm.googleapis.com/fcm/send/device-1" }
  let(:body) { { endpoint: endpoint, expirationTime: nil, keys: { p256dh: "p-key", auth: "a-key" } } }

  before do
    Current.company = company
    allow(PushSubscription).to receive(:configured?).and_return(true)
    allow(PushSubscription).to receive(:public_key).and_return("public-key")
    sign_in owner
  end

  def subscribe!(payload = body)
    post admin_push_subscription_path, params: payload.to_json,
                                       headers: { "CONTENT_TYPE" => "application/json", "ACCEPT" => "application/json" }
  end

  it "saves this device for the signed-in user" do
    subscribe!

    expect(response).to have_http_status(:created)
    expect(owner.push_subscriptions.pluck(:endpoint, :p256dh_key, :auth_key)).to eq([[endpoint, "p-key", "a-key"]])
    expect(cookies[:push_subscription_id]).to be_present
  end

  it "refuses an address that is not a push service" do
    subscribe!(body.merge(endpoint: "https://evil.test/hook"))

    expect(response).to have_http_status(:unprocessable_entity)
    expect(PushSubscription.count).to eq(0)
  end

  it "is unavailable while push is not configured" do
    allow(PushSubscription).to receive(:configured?).and_return(false)
    subscribe!

    expect(response).to have_http_status(:not_found)
  end

  it "turns this device off" do
    subscribe!
    delete admin_push_subscription_path, params: { endpoint: endpoint }.to_json,
                                         headers: { "CONTENT_TYPE" => "application/json" }

    expect(response).to have_http_status(:no_content)
    expect(owner.push_subscriptions).to be_empty
  end

  it "cannot turn off another user's device" do
    other = create(:user, :owner, company: company)
    PushSubscription.register!(user: other, endpoint: endpoint, p256dh: "p", auth: "a")

    delete admin_push_subscription_path, params: { endpoint: endpoint }.to_json,
                                         headers: { "CONTENT_TYPE" => "application/json" }

    expect(other.push_subscriptions.count).to eq(1)
  end

  it "stops pushes to this device on sign-out" do
    subscribe!
    delete destroy_user_session_path

    expect(PushSubscription.unscoped_by_company.where(user_id: owner.id)).to be_empty
  end

  it "makes admin pages installable and shows the banner and the device switch" do
    get admin_notifications_path

    expect(response.body).to include(%(<link rel="manifest" href="/app-manifest/#{company.id}">))
    expect(response.body).to include('id="push-banner"')
    expect(response.body).to include('data-push-notifications-public-key-value="public-key"')
    expect(response.body).to include('data-push-notifications-auto-value="false"')
  end

  it "does not offer the device switch while push is not configured" do
    allow(PushSubscription).to receive(:configured?).and_return(false)
    get admin_notifications_path

    expect(response.body).not_to include('data-push-notifications-auto-value="false"')
    expect(response.body).to include('data-push-notifications-public-key-value=""')
  end
end
