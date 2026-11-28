class ApplicationMailer < ActionMailer::Base
  # Sending needs MAIL_FROM (a verified SendGrid sender) and APP_HOST (the
  # host every link in an email points at).
  default from: -> { ENV.fetch("MAIL_FROM", "from@example.com") }
  layout "mailer"

  private

  def default_url_options
    { host: ENV.fetch("APP_HOST", "localhost:3000"), protocol: Rails.env.production? ? "https" : "http" }
  end

  # The signed "stop these emails" link for one scheduled email, kind being an
  # EmailSubscriptionsController::KINDS key.
  def opt_out_url(user, kind)
    column = EmailSubscriptionsController::KINDS.fetch(kind)
    email_subscription_url(kind: kind, token: user.signed_id(purpose: column))
  end
end
