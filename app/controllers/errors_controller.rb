# frozen_string_literal: true

# Renders the 404 page in place of Rails' static public/404.html, so a photo of
# the screen tells us what the user was trying to do: the full address (the
# browser bar is often cut off in the photo), which screen/action that address
# belongs to, why it failed, who was signed in, when, and the request id that
# matches the Heroku log line and the Rollbar item.
#
# It is called by config.exceptions_app (see config/application.rb), outside the
# normal controller stack, so it inherits from ActionController::Base on purpose:
# no sign-in, no Pundit, no subscription gate — none of those may raise here.
# Anything that does go wrong falls back to the static page.
class ErrorsController < ActionController::Base
  include Locale

  layout false

  HTTP_VERBS = %w[GET POST PATCH PUT DELETE].freeze

  def not_found
    @details = NotFoundDetails.new(request).to_h
    Rails.logger.warn("[404] #{log_line}")
    @home_path = home_path
    render :not_found, status: :not_found, formats: :html
  rescue StandardError => e
    Rails.logger.error("[404] error page failed: #{e.class}: #{e.message}")
    render file: Rails.public_path.join("404.html"), status: :not_found, layout: false, formats: :html
  end

  private

  # One greppable line, ids only (never whole records).
  def log_line
    d = @details
    {
      method: d[:method], path: d[:path], reason: d[:reason],
      routes: d[:routes].map { |r| "#{r[:verb]} #{r[:action]}" },
      record: d[:record], user_id: d[:user]&.id, company_id: d[:company]&.id,
      referrer: d[:referrer]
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

  # Works out everything the page shows from the failed request.
  class NotFoundDetails
    def initialize(request)
      @request = request
      @exception = request.env["action_dispatch.exception"]
    end

    def to_h
      {
        path: path,
        method: method,
        routes: routes,
        reason: reason,
        record: record,
        user: user,
        company: user&.company,
        referrer: referrer,
        back_path: back_path,
        at: Time.current,
        request_id: @request.request_id
      }
    end

    private

    # Path only: the query string may carry tokens, so it never goes on screen.
    def path
      @path ||= @request.env["action_dispatch.original_path"].presence || @request.path
    end

    def method
      @method ||= (@request.env["action_dispatch.original_request_method"].presence ||
                   @request.request_method).to_s.upcase
    end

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

    # Path only, like the address: no query string on screen.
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
end
