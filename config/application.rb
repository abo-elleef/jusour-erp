require_relative "boot"

require "rails"
# Pick the frameworks you want:
require "active_model/railtie"
require "active_job/railtie"
require "active_record/railtie"
require "active_storage/engine"
require "action_controller/railtie"
require "action_mailer/railtie"
require "action_mailbox/engine"
require "action_text/engine"
require "action_view/railtie"
require "action_cable/engine"
# require "rails/test_unit/railtie"

# Require the gems listed in Gemfile, including any gems
# you've limited to :test, :development, or :production.
Bundler.require(*Rails.groups)

module SaqrPos
  class Application < Rails::Application
    # Initialize configuration defaults for originally generated Rails version.
    config.load_defaults 7.1

    # Please, add to the `ignore` list any other `lib` subdirectories that do
    # not contain `.rb` files, or that should not be reloaded or eager loaded.
    # Common ones are `templates`, `generators`, or `middleware`, for example.
    config.autoload_lib(ignore: %w(assets tasks))

    # Configuration for the application, engines, and railties goes here.
    #
    # These settings can be overridden in specific environments using the files
    # in config/environments, which are processed later.
    #
    config.time_zone = "Cairo"

    # The business week runs Saturday to Friday — the weekend here is Friday and
    # Saturday, so a Monday-start week (Rails' default) splits every weekend
    # across two weeks. This is app-wide on purpose: payroll weeks, the overtime
    # check and every weekly report must agree on where a week starts.
    config.beginning_of_week = :saturday

    # An unreachable database is a temporary outage, not a bug: answer 503 so the
    # two are told apart on screen, in the router log and by the browser. The
    # lookup is by exact class name, so every subclass is listed.
    config.action_dispatch.rescue_responses.merge!(
      "ActiveRecord::ConnectionNotEstablished" => :service_unavailable,
      "ActiveRecord::DatabaseConnectionError" => :service_unavailable,
      "ActiveRecord::ConnectionTimeoutError" => :service_unavailable,
      "ActiveRecord::ConnectionFailed" => :service_unavailable
    )

    # 404, 422, 500 and 503 get an app page that says what happened and carries
    # the request id (ErrorsController); the static public/*.html pages are the
    # fallback, and answer every other status.
    config.exceptions_app = ->(env) { ErrorsController.exceptions_app(env) }
    # config.eager_load_paths << Rails.root.join("extras")

    # Don't generate system test files.
    config.generators.system_tests = nil

    config.generators do |g|
      g.orm :active_record, primary_key_type: :uuid
    end

    # Public storefronts answer on <subdomain>.<storefront_domain> (see
    # Storefront.subdomain_from_host). Blank turns subdomain routing off — the
    # /s/:company_slug path always works. Development uses *.localhost, which
    # browsers resolve to 127.0.0.1 with no DNS setup.
    config.x.storefront_domain = ENV.fetch("STOREFRONT_DOMAIN") { Rails.env.production? ? "" : "localhost" }

    config.autoload_paths << Rails.root.join("app/services")
    config.eager_load_paths << Rails.root.join("app/services")
  end
end
