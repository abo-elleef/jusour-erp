# frozen_string_literal: true

# A device (phone, tablet or browser) that accepted push notifications for a
# user. The browser hands us an endpoint on its vendor's push service plus two
# keys; Notifications::PushJob encrypts each notification with them and posts it
# to the endpoint, and the vendor delivers it even when Jusour is closed.
class PushSubscription < ApplicationRecord
  include Tenantable

  # Only the browser vendors' push services. The endpoint comes from the
  # browser, so without this anyone signed in could make the worker post to an
  # address of their choosing.
  PUSH_SERVICE_HOSTS = [
    "fcm.googleapis.com",          # Chrome, Edge on Android, Samsung Internet, Opera
    ".push.apple.com",             # Safari: macOS and iPhone home-screen apps
    ".push.services.mozilla.com",  # Firefox
    ".notify.windows.com"          # Edge on Windows
  ].freeze

  belongs_to :user

  validates :endpoint, :p256dh_key, :auth_key, presence: true
  validate :endpoint_is_a_push_service

  # Push is off until the VAPID keys are set (Heroku config vars, .env locally).
  def self.configured?
    ENV["VAPID_PUBLIC_KEY"].present? && ENV["VAPID_PRIVATE_KEY"].present?
  end

  def self.public_key
    ENV["VAPID_PUBLIC_KEY"].to_s
  end

  def self.vapid
    {
      subject: ENV.fetch("VAPID_SUBJECT", "mailto:support@jusour-erp.com"),
      public_key: ENV["VAPID_PUBLIC_KEY"],
      private_key: ENV["VAPID_PRIVATE_KEY"]
    }
  end

  # Saves the device for this user. An endpoint is one device, so one already
  # saved for someone else (a shared tablet, another company's login on the same
  # phone) moves to this user instead of notifying both.
  def self.register!(user:, endpoint:, p256dh:, auth:, locale: nil, user_agent: nil)
    subscription = unscoped_by_company.find_or_initialize_by(endpoint: endpoint.to_s)
    subscription.assign_attributes(
      company_id: user.company_id,
      user: user,
      p256dh_key: p256dh,
      auth_key: auth,
      locale: locale.to_s.presence_in(I18n.available_locales.map(&:to_s)),
      user_agent: user_agent.to_s.first(255).presence,
      last_used_at: Time.current
    )
    subscription.save!
    subscription
  end

  private

  def endpoint_is_a_push_service
    uri = URI.parse(endpoint.to_s)
    host = uri.host.to_s.downcase
    allowed = PUSH_SERVICE_HOSTS.any? { |h| h.start_with?(".") ? host.end_with?(h) : host == h }
    errors.add(:endpoint, :invalid) unless uri.is_a?(URI::HTTPS) && allowed
  rescue URI::InvalidURIError
    errors.add(:endpoint, :invalid)
  end
end
