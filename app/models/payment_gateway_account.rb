# frozen_string_literal: true

# A company's own merchant account at an online payment gateway — Paymob for
# now. The company signs its own Paymob contract, so card money settles to its
# bank, never to Jusour. Keys are encrypted at rest.
#
# A card payment is booked through a normal Sales::PaymentMethod (gateway
# "paymob", requires_approval false) whose treasury is where Paymob's money
# sits until Paymob pays it out to the bank. That method is created with the
# account (see Paymob::AccountSetup) and is never offered on the rep's invoice
# form — only the website's card checkout uses it.
class PaymentGatewayAccount < ApplicationRecord
  include Tenantable

  PROVIDERS = %w[paymob].freeze
  MODES = %w[test live].freeze

  belongs_to :sales_payment_method, class_name: "Sales::PaymentMethod", optional: true

  encrypts :secret_key, :public_key, :api_key, :hmac_secret

  validates :provider, inclusion: { in: PROVIDERS }, uniqueness: { scope: :company_id }
  validates :mode, inclusion: { in: MODES }
  validates :card_integration_id, format: { with: /\A\d+\z/ }, allow_blank: true
  validates :secret_key, :public_key, :hmac_secret, :card_integration_id, :sales_payment_method,
            presence: true, if: :enabled?
  validate :keys_match_mode, if: :enabled?

  def self.paymob = find_by(provider: "paymob")

  # The company's Paymob account, when card payment can be offered now.
  def self.card_ready
    account = paymob
    account if account&.ready?
  end

  def ready?
    enabled? && secret_key.present? && public_key.present? && hmac_secret.present? &&
      card_integration_id.present? && sales_payment_method&.active?
  end

  def test? = mode == "test"

  private

  # Paymob keys carry their mode ("egy_sk_test_…" / "egy_sk_live_…"); a live
  # key under a test switch (or the reverse) would charge real cards by mistake
  # or never charge at all.
  def keys_match_mode
    [[:secret_key, secret_key], [:public_key, public_key]].each do |field, value|
      next if value.blank?

      if value.include?("_test_") && !test?
        errors.add(field, :live_mode_test_key)
      elsif value.include?("_live_") && test?
        errors.add(field, :test_mode_live_key)
      end
    end
  end
end
