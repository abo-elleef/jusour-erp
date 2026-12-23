# frozen_string_literal: true

# A browser where a public-menu customer proved their phone. The cookie holds
# the raw token (CurrentMenuCustomer); only its digest is stored, so a database
# copy can't sign anyone in. Remembered for LIFETIME, pushed forward by use.
class CustomerDevice < ApplicationRecord
  include Tenantable

  LIFETIME = 180.days
  # How often a visit moves last_seen_at/expires_at forward (one write a day).
  TOUCH_EVERY = 1.day

  belongs_to :customer

  validates :phone, presence: true

  scope :active, ->(now = Time.current) { where(signed_out_at: nil).where("expires_at > ?", now) }

  def self.digest(token) = Digest::SHA256.hexdigest(token.to_s)

  # Returns [device, raw token]; the token goes into the cookie, never the DB.
  # phone: the number the code proved (local form); checkout uses it.
  def self.start!(customer:, phone:, user_agent:, now: Time.current)
    token = SecureRandom.urlsafe_base64(32)
    device = create!(company: customer.company, customer: customer, phone: phone, token_digest: digest(token),
                     user_agent: user_agent.to_s.first(255).presence, last_seen_at: now, expires_at: now + LIFETIME)
    [device, token]
  end

  def self.find_active(token, now: Time.current)
    return nil if token.blank?

    unscoped_by_company.active(now).find_by(token_digest: digest(token))
  end

  def touch_if_due!(now = Time.current)
    return false if last_seen_at > now - TOUCH_EVERY

    update_columns(last_seen_at: now, expires_at: now + LIFETIME, updated_at: now)
  end

  def sign_out!(now = Time.current)
    update!(signed_out_at: now) unless signed_out_at
  end
end
