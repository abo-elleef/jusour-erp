# frozen_string_literal: true

# One sign-in code sent to a phone on WhatsApp (CustomerSignIn::RequestCode).
# Only a digest of the code is kept. The rows are also the spam limits and the
# "codes sent this month" cost figure, so they are never deleted.
class CustomerPhoneCode < ApplicationRecord
  include Tenantable

  SENDERS = %w[own shared fake].freeze
  TTL = 10.minutes
  MAX_ATTEMPTS = 5

  validates :phone, :code_digest, :expires_at, presence: true
  validates :sender, inclusion: { in: SENDERS }

  scope :since, ->(time) { where(created_at: time..) }
  scope :usable, ->(now = Time.current) {
    where(consumed_at: nil).where("expires_at > ?", now).where("attempts < ?", MAX_ATTEMPTS)
  }

  def self.digest(code)
    OpenSSL::HMAC.hexdigest("SHA256", Rails.application.secret_key_base, "customer-phone-code:#{code}")
  end

  # Counts the attempt, then compares in constant time. Returns true once.
  def try!(code, now: Time.current)
    with_lock do
      next false if consumed_at || expires_at <= now || attempts >= MAX_ATTEMPTS

      increment!(:attempts)
      next false unless ActiveSupport::SecurityUtils.secure_compare(code_digest, self.class.digest(code.to_s))

      update!(consumed_at: now)
      true
    end
  end
end
