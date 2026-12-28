# frozen_string_literal: true

# One payment of a customer invoice paid by several methods
# (CustomerInvoice::SPLIT). Each follows its own method's rules:
#
#   cash              — received when the invoice is sent, into the drawer of
#                       whoever sent it
#   online            — waits for its own method's approver (pending), or is
#                       received at once when the method needs no approval
#   cash_on_delivery  — collected by the courier (on_delivery), charged to the
#                       shipping company at dispatch; never holds the invoice up
#
# Received means the money is ours: a receipt voucher from the customer is
# issued there and then (Sales::InvoicePayments), and the credit it leaves is
# held for this invoice until the invoice is confirmed and uses it.
class CustomerInvoicePayment < ApplicationRecord
  include Tenantable
  include MoneyInputs

  audited associated_with: :customer_invoice
  money_input :amount_cents

  DRAFT       = "draft"
  PENDING     = "pending"
  RECEIVED    = "received"
  REJECTED    = "rejected"
  ON_DELIVERY = "on_delivery"
  STATUSES = [DRAFT, PENDING, RECEIVED, REJECTED, ON_DELIVERY].freeze
  METHODS = %w[cash online cash_on_delivery].freeze

  belongs_to :customer_invoice, inverse_of: :invoice_payments
  belongs_to :sales_payment_method, class_name: "Sales::PaymentMethod", optional: true
  belongs_to :voucher, optional: true
  belongs_to :received_by, class_name: "User", optional: true
  belongs_to :rejected_by, class_name: "User", optional: true
  has_one_attached :proof_image

  validates :payment_method, inclusion: { in: METHODS }
  validates :status, inclusion: { in: STATUSES }
  validates :amount_cents, numericality: { greater_than: 0 }
  validates :sales_payment_method, presence: true, if: :online?
  validate :manual_method_only
  validate :received_payment_unchanged, on: :update

  before_validation :clear_method_unless_online
  before_destroy :keep_received, prepend: true

  scope :received, -> { where(status: RECEIVED) }
  scope :pending, -> { where(status: PENDING) }

  STATUSES.each { |value| define_method(:"#{value}?") { status == value } }

  def cash?             = payment_method == "cash"
  def online?           = payment_method == "online"
  def cash_on_delivery? = payment_method == "cash_on_delivery"

  def requires_approval? = online? && sales_payment_method&.requires_approval? != false
  def proof_missing? = online? && sales_payment_method&.requires_proof_image? == true && !proof_image.attached?

  # Form value: "cash", "cash_on_delivery" or an online method's id, so one
  # dropdown picks both.
  def method_choice
    online? ? sales_payment_method_id : payment_method
  end

  def method_choice=(value)
    if value.in?(METHODS - ["online"])
      assign_attributes(payment_method: value, sales_payment_method_id: nil)
    else
      assign_attributes(payment_method: "online", sales_payment_method_id: value.presence)
    end
  end

  def method_label
    return sales_payment_method.name if sales_payment_method

    I18n.t("sales.customer_invoices.payment_methods.#{payment_method}")
  end

  private

  def clear_method_unless_online
    self.sales_payment_method = nil unless online?
  end

  # A gateway (Paymob) payment is only ever settled by the gateway's callback.
  def manual_method_only
    return unless sales_payment_method

    errors.add(:sales_payment_method, :invalid) if sales_payment_method.gateway? || sales_payment_method.company_id != company_id
  end

  # Its voucher is already in the books.
  def received_payment_unchanged
    return unless status_in_database == RECEIVED
    return unless (changed & %w[amount_cents payment_method sales_payment_method_id status voucher_id]).any?

    errors.add(:base, I18n.t("sales.customer_invoices.errors.received_payment_locked"))
  end

  def keep_received
    return unless status_in_database == RECEIVED

    errors.add(:base, I18n.t("sales.customer_invoices.errors.received_payment_locked"))
    throw :abort
  end
end
