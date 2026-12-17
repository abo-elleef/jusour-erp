# frozen_string_literal: true

# Renders the error pages in place of Rails' static public/*.html, so a photo of
# the screen is enough to trace the problem. Every page carries the time and the
# request id that matches the Heroku log line and the Rollbar item. The address,
# the screen it belongs to, the error and the previous page are kept out of the
# customer's sight — they are in the log line.
#
#   404 not_found    — no such page, or the record behind it is gone
#   422 rejected     — expired security token, or a change the app refused
#   500 server_error — a bug
#   503 unavailable  — the database cannot be reached; must never query it
#
# It is called by config.exceptions_app (see config/application.rb), outside the
# normal controller stack, so it inherits from ActionController::Base on purpose:
# no sign-in, no Pundit, no subscription gate — none of those may raise here.
# Anything that does go wrong falls back to the static page.
class ErrorsController < ActionController::Base
  include Locale

  layout "error"

  HTTP_VERBS = %w[GET POST PATCH PUT DELETE].freeze

  ACTIONS = {
    "/404" => :not_found,
    "/422" => :rejected,
    "/500" => :server_error,
    "/503" => :unavailable
  }.freeze

  # Only browsers get the app pages (404 excepted, which always has). A JSON or
  # other non-page request keeps Rails' own answer.
  PAGE_FORMATS = [nil, :html, :turbo_stream, :all].freeze

  def self.exceptions_app(env)
    action_name = ACTIONS[env["PATH_INFO"]]
    return static_page(env) unless action_name && (action_name == :not_found || page_request?(env))

    action(action_name).call(env)
  rescue StandardError => e
    Rails.logger.error("[error page] failed: #{e.class}: #{e.message}")
    static_page(env)
  end

  def self.static_page(env)
    ActionDispatch::PublicExceptions.new(Rails.public_path).call(env)
  end

  def self.page_request?(env)
    PAGE_FORMATS.include?(ActionDispatch::Request.new(env).formats.first&.symbol)
  end
  private_class_method :static_page, :page_request?

  def not_found
    @details = NotFoundDetails.new(request).to_h
    Rails.logger.warn("[404] #{not_found_log_line}")
    @home_path = home_path
    mark_failed_submission
    render :not_found, status: :not_found, formats: :html
  rescue StandardError => e
    Rails.logger.error("[404] error page failed: #{e.class}: #{e.message}")
    render file: Rails.public_path.join("404.html"), status: :not_found, layout: false, formats: :html
  end

  def rejected
    render_failure(422)
  end

  def server_error
    render_failure(500)
  end

  def unavailable
    render_failure(503)
  end

  private

  def render_failure(status)
    @details = FailureDetails.new(request, status).to_h
    Rails.logger.error("[#{status}] #{failure_log_line}")
    @home_path = @details[:user] ? home_path : "/"
    mark_failed_submission
    render :failure, status: status, formats: :html
  rescue StandardError => e
    Rails.logger.error("[#{status}] error page failed: #{e.class}: #{e.message}")
    render file: Rails.public_path.join("#{status}.html"), status: status, layout: false, formats: :html
  end

  # Tells application.js to show this page itself after a form submission. Left
  # alone, Turbo reloads the current page on a 404 or 422 (the assets differ) and
  # says "Content missing" inside a frame, so the error is never seen.
  def mark_failed_submission
    response.headers["X-Error-Page"] = "1" unless %w[GET HEAD].include?(@details[:method])
  end

  # One greppable line, ids only (never whole records).
  def not_found_log_line
    d = @details
    {
      method: d[:method], path: d[:path], reason: d[:reason],
      routes: d[:routes].map { |r| "#{r[:verb]} #{r[:action]}" },
      record: d[:record], user_id: d[:user]&.id, company_id: d[:company]&.id,
      referrer: d[:referrer]
    }.to_json
  end

  def failure_log_line
    d = @details
    {
      method: d[:method], path: d[:path], reason: d[:reason], screen: d[:screen],
      error: d[:error], rollbar_id: d[:rollbar_id],
      user_id: d[:user]&.id, company_id: d[:company]&.id, referrer: d[:referrer]
    }.to_json
  end

  def home_path
    user = @details[:user]
    return "/users/sign_in" unless user

    if user.can_access_admin? then "/admin"
    elsif user.can_access_pos? then "/pos"
    else "/"
    end
  rescue StandardError
    "/"
  end

  # What every error page shows about the failed request.
  class RequestDetails
    def initialize(request)
      @request = request
      @exception = request.env["action_dispatch.exception"]
    end

    def to_h
      {
        path: path,
        method: method,
        user: user,
        company: user&.company,
        referrer: referrer,
        back_path: back_path,
        at: Time.current,
        request_id: @request.request_id,
        rollbar_id: @request.env["rollbar.exception_uuid"]
      }
    end

    private

    # Path only: the query string may carry tokens, so it is never used.
    def path
      @path ||= @request.env["action_dispatch.original_path"].presence || @request.path
    end

    def method
      @method ||= (@request.env["action_dispatch.original_request_method"].presence ||
                   @request.request_method).to_s.upcase
    end

    def user
      return @user if defined?(@user)

      @user = @request.env["warden"]&.user(:user)
    rescue StandardError
      @user = nil
    end

    def referrer_uri
      return @referrer_uri if defined?(@referrer_uri)

      ref = @request.referer
      @referrer_uri = ref.present? ? URI.parse(ref) : nil
    rescue URI::InvalidURIError
      @referrer_uri = nil
    end

    def same_host_referrer?
      referrer_uri&.host == @request.host
    end

    # Path only, like the address: no query string.
    def referrer
      return unless referrer_uri
      return referrer_uri.path if same_host_referrer?

      "#{referrer_uri.host}#{referrer_uri.path}"
    end

    # Only offered when the previous page was ours.
    def back_path
      referrer_uri.request_uri if same_host_referrer? && referrer_uri.path != path
    end
  end

  class NotFoundDetails < RequestDetails
    def to_h
      super.merge(routes: routes, reason: reason, record: record)
    end

    private

    # Every verb this address answers to, with the controller#action behind it.
    # Rails' catch-all routes (active storage etc.) are left out.
    def routes
      @routes ||= HTTP_VERBS.filter_map do |verb|
        found = Rails.application.routes.recognize_path(path, method: verb)
        next if found[:controller].blank? || found[:controller].start_with?("rails/")

        { verb: verb, action: "#{found[:controller]}##{found[:action]}" }
      rescue StandardError # RoutingError when nothing matches this verb
        nil
      end
    end

    # :missing_record — the screen exists but the thing it points to does not.
    # :wrong_method   — the address is an action button (POST etc.) that was
    #                   opened as a link: reload, typed URL, back button.
    # :no_such_page   — nothing in the app answers to this address.
    def reason
      return :missing_record if @exception.is_a?(ActiveRecord::RecordNotFound)
      return :no_such_page if routes.empty?
      return :wrong_method if routes.none? { |r| r[:verb] == method }

      :missing_record
    end

    def record
      return unless @exception.is_a?(ActiveRecord::RecordNotFound)

      model = @exception.model.presence
      label = model && model.safe_constantize&.model_name&.human
      { model: model, label: label || model, id: Array(@exception.id).join(", ").presence }
    end
  end

  # 422, 500 and 503.
  class FailureDetails < RequestDetails
    def initialize(request, status)
      super(request)
      @status = status
    end

    def to_h
      super.merge(
        status: @status,
        reason: reason,
        staff: staff?,
        screen: screen,
        error: @exception&.class&.name,
        retry: read?,
        unsure_if_saved: !read? && @status != 422
      )
    end

    private

    # :expired      — the security token is stale; nothing was run.
    # :rejected     — the app refused the change.
    # :server_error — a bug.
    # :unavailable  — the database cannot be reached.
    def reason
      case @status
      when 503 then :unavailable
      when 422 then @exception.is_a?(ActionController::InvalidAuthenticityToken) ? :expired : :rejected
      else :server_error
      end
    end

    # Taken from the request itself, not looked up in the routes: matching a
    # route can query the database (Storefront.host_match?). Blank when the
    # request failed before a route was found.
    def screen
      params = @request.path_parameters
      "#{params[:controller]}##{params[:action]}" if params[:controller].present?
    end

    # Menus and storefronts are read by a client's own customers, under the
    # client's brand: no Jusour mark or staff links there, nor when we cannot
    # tell which screen it was.
    def staff?
      screen.present? && !screen.start_with?("public/")
    end

    # Loading the user is a query, so it is not tried while the database is down.
    def user
      super unless @status == 503
    end

    def read?
      %w[GET HEAD].include?(method)
    end

    # A failed form often posts to the address of the page it is on.
    def back_path
      referrer_uri.request_uri if same_host_referrer? && (!read? || referrer_uri.path != path)
    end
  end
end
