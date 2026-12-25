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
#   card              — paid on Paymob's checkout page; skips review
#
# Card orders never wait for sales. They start as `awaiting_payment`; Paymob's
# signed callback (StorefrontOrders::RecordPayment) marks them paid and
# StorefrontOrders::AutoConfirm turns them into a confirmed, settled invoice
# (`converted`). A refused card goes to `payment_failed` (the visitor may try
# again); money that arrives but cannot be booked — a wrong amount, an order
# already rejected, an invoice that fails to save — parks the order as
# `needs_attention` and alerts the web rep. The money is safe at Paymob either
# way. Unpaid card orders expire after a day. Card money given back
# (StorefrontOrders::RefundPayment) is kept per transaction in card_refunds, and
# the order ends as `refunded`.
class StorefrontOrderRequest < ApplicationRecord
  include Tenantable
  include DeliveryFeeDiscount

  STATUSES = %w[pending_review awaiting_payment payment_failed needs_attention converted refunded rejected expired].freeze
  # Open card orders: still waiting for Paymob, or refused and retryable.
  UNPAID_CARD_STATUSES = %w[awaiting_payment payment_failed].freeze
  ATTENTION_REASONS = %w[amount_mismatch not_open duplicate_payment invoice_failed confirm_failed refund_not_booked].freeze
  # Reasons staff can fix and retry; the rest need a refund or a call.
  RETRYABLE_REASONS = %w[invoice_failed confirm_failed].freeze
  CARD_EXPIRY = 24.hours
  # How long an unanswered refund keeps others from starting one.
  REFUND_CLAIM = 2.minutes
  FULFILLMENTS = %w[pickup delivery].freeze
  PAYMENT_CHOICES = %w[cash cash_on_delivery method card].freeze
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
  validates :sales_payment_method, presence: true, if: -> { method_payment? || card_payment? }
  validates :email, presence: true, if: :card_payment?
  validates :attention_reason, inclusion: { in: ATTENTION_REASONS }, allow_nil: true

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
  def card_payment? = payment_choice == "card"
  def paid? = paid_at.present?

  # Sent to Paymob as special_reference, which comes back in callbacks as
  # merchant_order_id. Each attempt needs a fresh one; "." never appears in a
  # token, so the token is everything before the last dot.
  def paymob_reference = "#{token}.#{payment_attempts}"
  def self.token_from_paymob_reference(reference) = reference.to_s.rpartition(".").first.presence

  def record_payment_event!(event)
    update!(payment_events: payment_events + [event.merge("at" => Time.current.iso8601)])
  end

  def refunded_transaction?(transaction_id) = card_refunds.key?(transaction_id.to_s)
  # The payment the invoice was settled with went back to the customer.
  def money_refunded? = paymob_transaction_id.present? && refunded_transaction?(paymob_transaction_id)
  # Started and its outcome not known yet; such an order isn't invoiced or shipped.
  def refund_unsettled? = refund_started_at.present?
  def refund_in_progress? = refund_unsettled? && refund_started_at > REFUND_CLAIM.ago

  # Card money we hold that no invoice covers => what to give back next.
  def refund_target
    extra = payment_events.find do |event|
      event["kind"] == "transaction" && event["success"] && !event["pending"] && !event["ignored"] &&
        event["transaction_id"] != paymob_transaction_id && !refunded_transaction?(event["transaction_id"])
    end
    return { transaction_id: extra["transaction_id"], amount_cents: extra["amount_cents"] } if paid? && extra
    return if !paid? || money_refunded? || live_invoice?

    { transaction_id: paymob_transaction_id, amount_cents: paid_amount_cents }
  end

  # Where the order stands once a refund went through; it stays as it is while
  # more money is still to go back.
  def close_after_refund!
    return if refund_target

    update!(status: live_invoice? ? "converted" : "refunded", attention_reason: nil, attention_detail: nil)
  end

  def live_invoice? = customer_invoice.present? && !customer_invoice.void?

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
    return I18n.t("public.storefront.checkout.payment.card", locale: locale) if card_payment?

    I18n.t("public.storefront.checkout.payment.#{payment_choice}", locale: locale)
  end

  # Other requests from the same phone, newest first — shown to the reviewer.
  def same_phone_requests
    self.class.where(phone: phone).where.not(id: id).recent_first
  end
end
