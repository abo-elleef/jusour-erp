# frozen_string_literal: true

# A company's own WhatsApp Cloud API sender: its own Meta account and number,
# billed to its own card, like PaymentGatewayAccount for Paymob. Used first for
# the public-menu sign-in codes; without one, Whatsapp::Sender falls back to
# Jusour's shared number (docs/plans/whatsapp-customer-sign-in.md).
class WhatsappAccount < ApplicationRecord
  include Tenantable

  encrypts :access_token

  validates :company_id, uniqueness: true
  validates :phone_number_id, :business_account_id, format: { with: /\A\d+\z/ }, allow_blank: true
  validates :auth_template_name, format: { with: /\A[a-z0-9_]+\z/ }
  validates :phone_number_id, :access_token, presence: true, if: :enabled?

  def self.current = first

  def ready?
    enabled? && phone_number_id.present? && access_token.present? && auth_template_name.present?
  end
end
