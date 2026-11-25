# frozen_string_literal: true

require "rails_helper"

# The 404 page shown in production instead of public/404.html: a photo of it
# must be enough to see what the address was for and why it failed.
RSpec.describe "404 page", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { create(:company, name: "Saqr Test Co") }
  let(:manager) { create(:user, :manager, company: company, name: "Mona Manager") }

  # Behave like production: render the exceptions app instead of raising.
  around do |example|
    env_config = Rails.application.env_config
    original = env_config.slice("action_dispatch.show_exceptions", "action_dispatch.show_detailed_exceptions")
    env_config["action_dispatch.show_exceptions"] = :all
    env_config["action_dispatch.show_detailed_exceptions"] = false
    example.run
  ensure
    env_config.merge!(original)
  end

  before { Current.company = company }

  it "explains a missing record behind a real screen" do
    sign_in manager
    missing_id = SecureRandom.uuid

    post "/pos/orders/#{missing_id}/resume", headers: { "HTTP_REFERER" => "http://www.example.com/pos/orders" }

    expect(response).to have_http_status(:not_found)
    body = response.body
    expect(body).to include("POST /pos/orders/#{missing_id}/resume")
    expect(body).to include("pos/orders#resume")
    expect(body).to include(missing_id)
    expect(body).to include("missing_record")
    expect(body).to include("Mona Manager")
    expect(body).to include("Saqr Test Co")
    expect(body).to include(response.request.request_id) if response.request.request_id
    expect(body).to include('href="/pos/orders"') # back link to our own page
  end

  it "explains a button address opened as a link" do
    sign_in manager

    get "/pos/orders/#{SecureRandom.uuid}/resume"

    expect(response).to have_http_status(:not_found)
    expect(response.body).to include("wrong_method")
    expect(response.body).to include("POST → pos/orders#resume")
  end

  it "says when no page has the address, even signed out" do
    get "/no/such/page"

    expect(response).to have_http_status(:not_found)
    expect(response.body).to include("no_such_page")
    expect(response.body).to include("GET /no/such/page")
    expect(response.body).to include(I18n.t("errors.not_found.signed_out"))
  end

  it "never puts the query string on screen" do
    get "/no/such/page?token=secret123"

    expect(response.body).not_to include("secret123")
  end

  it "speaks Arabic when the session is in Arabic" do
    get "/no/such/page?locale=ar"

    expect(response.body).to include('dir="rtl"')
    expect(response.body).to include("الصفحة دي مش موجودة")
  end
end
