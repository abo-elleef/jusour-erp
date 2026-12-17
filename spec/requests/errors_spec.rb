# frozen_string_literal: true

require "rails_helper"

# The error pages shown in production instead of public/*.html: a photo of one
# must be enough to trace the problem, without showing technical details.
RSpec.describe "Error pages", type: :request do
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
    allow(Rails.logger).to receive(:warn).and_call_original
    sign_in manager
    missing_id = SecureRandom.uuid

    post "/pos/orders/#{missing_id}/resume", headers: { "HTTP_REFERER" => "http://www.example.com/pos/orders" }

    expect(response).to have_http_status(:not_found)
    body = response.body
    expect(body).to include(I18n.t("errors.not_found.reasons.missing_record.title"))
    expect(body).not_to include("/pos/orders/#{missing_id}")
    expect(body).not_to include("pos/orders#resume")
    expect(body).not_to include(missing_id)
    expect(Rails.logger).to have_received(:warn)
      .with(a_string_including("[404]", "/pos/orders/#{missing_id}/resume", "pos/orders#resume", "missing_record"))
    expect(body).to include("Mona Manager")
    expect(body).to include("Saqr Test Co")
    expect(body).to include(response.headers["X-Request-Id"])
    expect(body).to include('href="/pos/orders"') # back link to our own page
  end

  it "explains a button address opened as a link" do
    sign_in manager

    get "/pos/orders/#{SecureRandom.uuid}/resume"

    expect(response).to have_http_status(:not_found)
    expect(response.body).to include(I18n.t("errors.not_found.reasons.wrong_method.title"))
    expect(response.body).not_to include("pos/orders#resume")
  end

  it "says when no page has the address, even signed out" do
    get "/no/such/page"

    expect(response).to have_http_status(:not_found)
    expect(response.body).to include(I18n.t("errors.not_found.reasons.no_such_page.title"))
    expect(response.body).not_to include("/no/such/page")
    expect(response.body).to include(I18n.t("errors.page.signed_out"))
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

  # Raise from inside a real action, after sign-in has run.
  def break_action(controller, action, error)
    allow_any_instance_of(controller).to receive(action).and_raise(error)
  end

  describe "500" do
    it "shows the reference but no technical details, which go to the log" do
      allow(Rails.logger).to receive(:error).and_call_original
      sign_in manager
      break_action(Pos::OrdersController, :index, NoMethodError.new("secret customer detail"))

      get "/pos/orders?token=secret123&locale=en", headers: { "HTTP_REFERER" => "http://www.example.com/pos" }

      expect(response).to have_http_status(:internal_server_error)
      body = response.body
      expect(body).to include("Something went wrong on our side", "Mona Manager", "Saqr Test Co", "Cairo", 'href="/pos"')
      expect(body).to include("Try again")
      expect(response.headers).not_to include("X-Error-Page")
      expect(body).to include(response.headers["X-Request-Id"])
      expect(body).not_to include("GET /pos/orders")
      expect(body).not_to include("pos/orders#index")
      expect(body).not_to include("NoMethodError")
      expect(body).not_to include("secret customer detail")
      expect(Rails.logger).to have_received(:error)
        .with(a_string_including("[500]", "/pos/orders", "pos/orders#index", "NoMethodError"))
      expect(body).not_to include("secret123")
      expect(body).not_to include(I18n.t("errors.failure.unsure_if_saved", locale: :en))
    end

    it "shows the Rollbar id when the error was reported" do
      break_action(HomeController, :index, RuntimeError.new("x"))

      get "/", env: { "rollbar.exception_uuid" => "abc-rollbar-uuid" }

      expect(response.body).to include("abc-rollbar-uuid")
    end

    it "warns before repeating a button press and offers no retry" do
      sign_in manager
      break_action(Pos::OrdersController, :resume, RuntimeError.new("x"))

      post "/pos/orders/#{SecureRandom.uuid}/resume?locale=en", headers: { "HTTP_REFERER" => "http://www.example.com/pos/orders" }

      expect(response).to have_http_status(:internal_server_error)
      expect(response.body).to include(I18n.t("errors.failure.unsure_if_saved", locale: :en))
      expect(response.headers["X-Error-Page"]).to eq("1")
      expect(response.body).not_to include("Try again")
      expect(response.body).to include('href="/pos/orders"')
    end

    it "shows no brand or internals on a client's public page" do
      break_action(Public::MenusController, :index, NoMethodError.new("x"))

      get "/m/#{company.slug}?locale=en"

      expect(response).to have_http_status(:internal_server_error)
      expect(response.body).to include(response.headers["X-Request-Id"])
      expect(response.body).not_to include("NoMethodError")
      expect(response.body).not_to include("public/menus")
      expect(response.body).not_to include("Go to home")
      expect(response.body).not_to include(I18n.t("brand.name", locale: :en))
    end

    it "keeps a JSON answer for JSON requests" do
      break_action(HomeController, :index, RuntimeError.new("x"))

      get "/", headers: { "ACCEPT" => "application/json" }

      expect(response).to have_http_status(:internal_server_error)
      expect(response.parsed_body).to eq("status" => 500, "error" => "Internal Server Error")
    end

    it "falls back to the static page when the app page fails" do
      break_action(HomeController, :index, RuntimeError.new("x"))
      allow(ErrorsController::FailureDetails).to receive(:new).and_raise("broken")

      get "/"

      expect(response).to have_http_status(:internal_server_error)
      expect(response.body).to eq(Rails.public_path.join("500.html").read)
    end
  end

  describe "503" do
    [
      ActiveRecord::ConnectionNotEstablished, ActiveRecord::DatabaseConnectionError,
      ActiveRecord::ConnectionTimeoutError, ActiveRecord::ConnectionFailed
    ].each do |error|
      it "answers #{error} as a temporary outage" do
        break_action(HomeController, :index, error.new("connection to server failed"))

        get "/?locale=en"

        expect(response).to have_http_status(:service_unavailable)
        expect(response.body).to include("The system is temporarily unavailable", "Try again")
        expect(response.body).not_to include(error.name)
        expect(response.body).not_to include("connection to server failed")
      end
    end

    it "never queries the database" do
      env = Rack::MockRequest.env_for("/503", "HTTP_ACCEPT" => "text/html")
      warden = double("warden")
      expect(warden).not_to receive(:user)
      env.merge!("warden" => warden, "action_dispatch.original_path" => "/pos/orders",
                 "action_dispatch.exception" => ActiveRecord::ConnectionNotEstablished.new("x"),
                 "action_dispatch.request.path_parameters" => { controller: "pos/orders", action: "index" })
      queries = []
      counter = ->(*, payload) { queries << payload[:sql] }

      status, _, body = ActiveSupport::Notifications.subscribed(counter, "sql.active_record") do
        ErrorsController.exceptions_app(env)
      end

      expect(status).to eq(503)
      html = +""
      body.each { |part| html << part }
      expect(html).to include(I18n.t("errors.failure.reasons.unavailable.title"))
      expect(queries).to be_empty
    end
  end

  describe "422" do
    it "explains an expired page" do
      break_action(HomeController, :index, ActionController::InvalidAuthenticityToken.new)

      get "/?locale=en"

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.body).to include("This page has expired")
    end

    it "does not call a refused change an expired page" do
      break_action(HomeController, :index, ActiveRecord::RecordNotSaved.new("x"))

      get "/?locale=en"

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.body).to include("This change was not accepted")
    end
  end
end
