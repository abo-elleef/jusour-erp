# frozen_string_literal: true

# A visitor's basket sent from the public storefront (distribution companies).
# It is not an invoice yet: it waits as `pending_review` until someone in sales
# converts it into a draft CustomerInvoice (StorefrontOrders::ConvertService) or
# rejects it. Kept apart from CustomerInvoice so spam and abandoned baskets never
# use up SI- numbers, touch stock, or show in sales reports.
#
# payment_choice:
#   cash              — pickup, paid at the branch
#   cash_on_delivery  — delivery, the shipping company collects
#   method            — a Sales::PaymentMethod (InstaPay, Vodafone Cash, ...),
#                       with a proof photo when the method asks for one
class StorefrontOrderRequest < ApplicationRecord
  include Tenantable

  STATUSES = %w[pending_review converted rejected].freeze
  FULFILLMENTS = %w[pickup delivery].freeze
  PAYMENT_CHOICES = %w[cash cash_on_delivery method].freeze
  REJECT_REASONS = %w[out_of_stock out_of_area unreachable suspicious duplicate other].freeze
  PROOF_CONTENT_TYPES = OnlineOrderRequest::PROOF_CONTENT_TYPES
  PROOF_MAX_SIZE = OnlineOrderRequest::PROOF_MAX_SIZE

  belongs_to :storefront
  belongs_to :location
  belongs_to :customer, optional: true
  belongs_to :delivery_area, optional: true
  belongs_to :shipping_company, optional: true
  belongs_to :sales_payment_method, class_name: "Sales::PaymentMethod", optional: true
  belongs_to :customer_invoice, optional: true
  belongs_to :decided_by, class_name: "User", optional: true

  has_one_attached :payment_proof_image

  validates :status, inclusion: { in: STATUSES }
  validates :fulfillment, inclusion: { in: FULFILLMENTS }
  validates :payment_choice, inclusion: { in: PAYMENT_CHOICES }
  validates :reject_reason, inclusion: { in: REJECT_REASONS }, allow_nil: true
  validates :customer_name, :phone, :token, presence: true
  validates :address, presence: true, if: :delivery?
  validates :delivery_area, :shipping_company, presence: true, if: :delivery?
  validates :sales_payment_method, presence: true, if: :method_payment?

  before_validation { self.token ||= SecureRandom.urlsafe_base64(18) }

  scope :recent_first, -> { order(created_at: :desc) }

  STATUSES.each do |name|
    scope name, -> { where(status: name) }
    define_method(:"#{name}?") { status == name }
  end

  def self.acceptable_proof?(file)
    OnlineOrderRequest.acceptable_proof?(file)
  end

  def to_param = token

  def delivery? = fulfillment == "delivery"
  def pickup? = fulfillment == "pickup"
  def method_payment? = payment_choice == "method"

  def lines = quote.fetch("lines", [])

  # Which CustomerInvoice#payment_method this request becomes.
  def invoice_payment_method
    case payment_choice
    when "cash" then CustomerInvoice::CASH
    when "cash_on_delivery" then CustomerInvoice::CASH_ON_DELIVERY
    else CustomerInvoice::ONLINE
    end
  end

  def payment_label(locale: I18n.locale)
    return sales_payment_method&.name if method_payment?

    I18n.t("public.storefront.checkout.payment.#{payment_choice}", locale: locale)
  end

  # Other requests from the same phone, newest first — shown to the reviewer.
  def same_phone_requests
    self.class.where(phone: phone).where.not(id: id).recent_first
  end
end
