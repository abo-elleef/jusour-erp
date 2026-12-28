# frozen_string_literal: true

# A B2B sales invoice — the customer-side mirror of VendorInvoice. Built as a
# draft, then confirmed (see Sales::ConfirmCustomerInvoiceService), which raises
# AR and deducts stock. Prices are firm at sale.
class CustomerInvoice < ApplicationRecord
  include Tenantable
  include MoneyInputs
  money_input :delivery_fee_cents, :standard_delivery_fee_cents, :discount_amount_cents

  # historical = a sale that really happened before this system, imported from the
  # previous one. It counts as a sale in the operational sales reports, but it
  # never touches the ledger, AR or stock — the money and the goods moved long
  # before we existed, so replaying them would double-count. It is terminal: a
  # historical invoice can't be confirmed (see Sales::ConfirmCustomerInvoiceService).
  # pending_payment_confirmation = a draft submitted with an online payment
  # method, sitting in the approval queue (see Sales::ConfirmCustomerInvoiceService)
  # until someone with sales:confirm_payments approves or rejects it. Stock
  # has not moved yet — that still only happens on confirm.
  STATUSES = %w[draft pending_payment_confirmation confirmed historical void].freeze
  PAYMENT_STATUSES = %w[unpaid partially_paid paid].freeze
  FULFILLMENT_METHODS = %w[pickup delivery].freeze
  DISCOUNT_TYPES = %w[percentage fixed_amount].freeze
  # A delivery's own track, separate from payment (status) — nil for pickup:
  #   waiting_for_shipping (confirmed) → shipped (handed to the courier, at
  #   dispatch) → shipping_completed (the courier's system shows it delivered;
  #   marked by whoever holds sales:complete_shipping). Completion moves no money.
  SHIPPING_STATUSES = %w[waiting_for_shipping shipped shipping_completed].freeze
  # Where an invoice is in its life, as one value: the status, except that a
  # confirmed delivery is described by its shipping step and a confirmed pickup
  # is just "confirmed". Drives the owner's role × stage grid (Sales::StageAccess).
  STAGES = %w[draft pending_payment_confirmation confirmed waiting_for_shipping shipped
              shipping_completed void historical].freeze

  # How the sale is settled.
  #   on_account        — the credit sale this module was built for; raises a receivable.
  #   cash               — paid at the counter on the spot; banks straight into a treasury.
  #   cash_on_delivery   — a delivery where the shipping company collects cash from the
  #                        customer and owes it to us until they remit it. Nothing is
  #                        banked at confirm — see Sales::DispatchCustomerInvoiceService.
  #   online             — a configurable online method (Sales::PaymentMethod); needs
  #                        approval before it settles (see pending_payment_confirmation).
  #   customer_credit    — paid in full from credit the customer already holds with us
  #                        (a negative AR balance, usually left by a credit note). No
  #                        approval and no treasury: confirm refuses unless the credit
  #                        covers the whole total.
  #   split              — several payments (CustomerInvoicePayment), each by its own
  #                        method, approved by its own approver and booked as it comes
  #                        in. Confirmed once none is waiting — see Sales::InvoicePayments.
  ON_ACCOUNT = "on_account"
  CASH = "cash"
  CASH_ON_DELIVERY = "cash_on_delivery"
  ONLINE = "online"
  CUSTOMER_CREDIT = "customer_credit"
  SPLIT = "split"
  PAID_NOW_METHODS = [CASH, CASH_ON_DELIVERY, ONLINE, SPLIT, CUSTOMER_CREDIT].freeze
  PAYMENT_METHODS = [ON_ACCOUNT, *PAID_NOW_METHODS].freeze
  # Methods that can collect the rest after the customer's credit is used first
  # (use_customer_credit). customer_credit_cents is the part the credit paid,
  # fixed when the draft is confirmed or sent for approval; the method's own
  # rules (approval, proof, courier) then apply to #collect_cents only. An
  # invoice the credit covers in full becomes plain CUSTOMER_CREDIT instead.
  CREDIT_SPLIT_METHODS = [CASH, CASH_ON_DELIVERY, ONLINE, SPLIT].freeze

  # Every change (status, payment, shipping, edits) with who made it — read by
  # Sales::CustomerInvoiceTimeline. Line changes land in associated_audits.
  audited associated_with: :company, except: :submission_token
  has_associated_audits

  belongs_to :customer
  include RestoresCustomer
  belongs_to :user
  belongs_to :location
  # Set when the sale is paid at the counter rather than put on account: the
  # treasury the money went into. Its presence is what makes this a cash sale.
  belongs_to :treasury, optional: true
  # The teammate credited with the sale (drives their sales bonus), separate from
  # `user` who recorded it. Defaults to the recorder.
  belongs_to :salesperson, class_name: "User", optional: true
  # Required when fulfillment_method is "delivery" — see validate :shipping_company_required_for_delivery.
  belongs_to :shipping_company, optional: true
  # Required when payment_method is "online" — which configured method/treasury was used.
  belongs_to :sales_payment_method, class_name: "Sales::PaymentMethod", optional: true
  belongs_to :shipping_completed_by, class_name: "User", optional: true
  belongs_to :voided_by, class_name: "User", optional: true

  # Evidence of payment — an InstaPay/bank-transfer screenshot, mainly. Mirrors
  # VendorInvoice#invoice_image: one attachment, replace to change, no delete.
  has_one_attached :payment_proof_image

  # Shipping proof (optional): the courier's waybill photo and tracking
  # number, added at dispatch or any time after on a shipped delivery. Pure
  # record-keeping — no money, stock or shipping-status effect.
  has_one_attached :waybill_image
  WAYBILL_IMAGE_CONTENT_TYPES = %w[image/jpeg image/png image/webp image/heic image/heif].freeze
  WAYBILL_IMAGE_MAX_SIZE = 10.megabytes

  before_validation :default_salesperson
  has_many :customer_invoice_lines, -> { order(:position, :created_at) },
    dependent: :destroy, inverse_of: :customer_invoice
  # Bundles sold on this invoice; their products are lines above, pointing back
  # (see Sales::BundleLines). Declared after the lines on purpose: autosave runs
  # in declaration order, so a removed bundle's lines are deleted before it.
  has_many :customer_invoice_bundles, -> { order(:position, :created_at) },
    dependent: :destroy, inverse_of: :customer_invoice

  # The payments of a SPLIT invoice; empty for every other method.
  has_many :invoice_payments, -> { order(:created_at) }, class_name: "CustomerInvoicePayment",
    dependent: :destroy, inverse_of: :customer_invoice

  has_many :payment_allocations, as: :settles, dependent: :destroy
  has_many :tickets, dependent: :nullify
  # The website order it was made from, if any.
  has_one :storefront_order_request
  has_many :credit_notes, dependent: :nullify
  has_many :payment_vouchers, -> { distinct.active.order(voucher_date: :desc, created_at: :desc) },
           through: :payment_allocations, source: :payment, source_type: "Voucher"

  accepts_nested_attributes_for :customer_invoice_lines, allow_destroy: true,
    reject_if: proc { |attrs| attrs["ingredient_id"].blank? }
  accepts_nested_attributes_for :customer_invoice_bundles, allow_destroy: true,
    reject_if: proc { |attrs| attrs["bundle_id"].blank? && attrs["id"].blank? }
  accepts_nested_attributes_for :invoice_payments, allow_destroy: true,
    reject_if: proc { |attrs| attrs["id"].blank? && attrs["amount_pounds"].blank? && attrs["method_choice"].blank? }

  # A received payment is in the books, so whatever a form sends for it is
  # dropped here, the way a bundle's lines are above.
  def invoice_payments_attributes=(attributes)
    received_ids = invoice_payments.select { |payment| payment.status_in_database == "received" }.map { |payment| payment.id.to_s }
    list = attributes.respond_to?(:to_h) && !attributes.is_a?(Array) ? attributes.to_h.values : Array(attributes)
    super(list.reject { |attrs| received_ids.include?((attrs["id"] || attrs[:id]).to_s) })
  end

  # A bundle's lines are changed only through the bundle. Anything a form sends
  # for one of them (price, quantity, removal) is dropped here, before nested
  # attributes apply it.
  def customer_invoice_lines_attributes=(attributes)
    bundled_ids = customer_invoice_lines.select(&:bundled?).map { |line| line.id.to_s }
    if bundled_ids.any?
      list = attributes.respond_to?(:to_h) && !attributes.is_a?(Array) ? attributes.to_h.values : Array(attributes)
      attributes = list.reject { |attrs| bundled_ids.include?((attrs["id"] || attrs[:id]).to_s) }
    end
    super(attributes)
  end

  monetize :total_cents
  monetize :amount_paid_cents
  monetize :delivery_fee_cents
  monetize :discount_cents
  monetize :standard_delivery_fee_cents

  validates :invoice_date, presence: true
  validates :status, inclusion: { in: STATUSES }
  validates :payment_status, inclusion: { in: PAYMENT_STATUSES }
  validates :payment_method, inclusion: { in: PAYMENT_METHODS }
  validates :fulfillment_method, inclusion: { in: FULFILLMENT_METHODS }
  validates :shipping_status, inclusion: { in: SHIPPING_STATUSES }, allow_nil: true
  validates :invoice_number, presence: true,
    uniqueness: { scope: :company_id, case_sensitive: false }
  validates :customer_credit_cents, numericality: { greater_than_or_equal_to: 0 }
  validates :delivery_fee_cents, numericality: { greater_than_or_equal_to: 0 }
  validates :standard_delivery_fee_cents, numericality: { greater_than_or_equal_to: 0 }
  validate :shipping_company_required_for_delivery
  validate :sales_payment_method_required_for_online
  validate :delivery_fee_within_standard
  validate :received_payments_keep_customer_and_method, on: :update
  validates :discount_type, inclusion: { in: DISCOUNT_TYPES }, allow_nil: true
  validates :discount_percent, numericality: { greater_than: 0, less_than_or_equal_to: 100 }, if: -> { discount_type == "percentage" }
  validates :discount_amount_cents, numericality: { greater_than: 0 }, if: -> { discount_type == "fixed_amount" }
  validates :discount_notes, length: { maximum: 1000 }
  validate :waybill_image_acceptable
  validates :shipping_tracking_number, length: { maximum: 100 }
  validates :delivery_address, length: { maximum: 1000 }
  normalizes :delivery_address, with: ->(value) { value.strip.presence }
  normalizes :shipping_tracking_number, with: ->(value) { value.strip.presence }

  before_validation :assign_invoice_number, on: :create
  before_validation :default_blank_delivery_fees
  before_validation :zero_delivery_fees_for_pickup
  before_validation :resolve_delivery_address
  before_validation :sync_bundle_lines
  before_validation :drop_payments_unless_split
  before_validation :normalize_discount
  before_validation :normalize_customer_credit
  before_save :recalculate_total
  before_save :start_shipping_track
  after_save :save_delivery_address_to_customer
  after_commit :notify_stage_entered, on: %i[create update]
  after_commit :move_customer_follow_up, on: :update, if: -> { saved_change_to_status?(to: "confirmed") }

  # Form checkbox: also keep the typed delivery address on the customer, so
  # the next invoice (and the customer page) has it without a separate edit.
  attribute :save_address_to_customer, :boolean, default: false

  scope :draft, -> { where(status: "draft") }
  scope :pending_payment_confirmation, -> { where(status: "pending_payment_confirmation") }
  scope :confirmed, -> { where(status: "confirmed") }
  scope :historical, -> { where(status: "historical") }
  scope :on_account, -> { where(payment_method: ON_ACCOUNT) }
  scope :paid_on_issue, -> { where.not(payment_method: ON_ACCOUNT) }
  # Every invoice that represents a real sale, whether we booked it or inherited it.
  # This is what sales reporting counts; `confirmed` alone is what the ledger knows.
  scope :realized, -> { where(status: %w[confirmed historical]) }
  scope :outstanding, -> { where(status: "confirmed", payment_status: %w[unpaid partially_paid]) }
  scope :recent, -> { order(invoice_date: :desc, created_at: :desc) }
  scope :waiting_for_shipping, -> { where(shipping_status: "waiting_for_shipping") }

  # Invoices at any of the given STAGES (see #stage).
  def self.in_stages(stages)
    stages = Array(stages).map(&:to_s) & STAGES
    return none if stages.empty?

    relation = where(status: stages & %w[draft pending_payment_confirmation void historical])
    shipping = stages & SHIPPING_STATUSES
    relation = relation.or(where(status: "confirmed", shipping_status: shipping)) if shipping.any?
    relation = relation.or(where(status: "confirmed", shipping_status: nil)) if stages.include?("confirmed")
    relation
  end

  # "SI-<year>-<sequence>", company-wide, resetting each year — same scheme as
  # vendor invoices (VI-) and journal entries.
  def self.next_invoice_number(company: Current.company, year: Date.current.year)
    prefix = "SI-#{year}-"
    return "#{prefix}00001" if company.blank?

    max_seq = unscoped_by_company
      .where(company_id: company.id)
      .where("invoice_number ~ ?", "^SI-#{year}-[0-9]+$")
      .maximum(Arel.sql("CAST(SUBSTRING(invoice_number FROM #{prefix.length + 1}) AS INTEGER)"))

    format("%s%05d", prefix, (max_seq || 0) + 1)
  end

  def draft?      = status == "draft"
  def pending_payment_confirmation? = status == "pending_payment_confirmation"
  def confirmed?  = status == "confirmed"
  def historical? = status == "historical"
  def void?       = status == "void"

  # Nothing has posted yet in either state — no stock deducted, no treasury or
  # AR entry — so voiding is just marking it dead, the same reasoning
  # Sales::CreditNotesController#void uses for a draft credit note. A confirmed
  # invoice already moved stock/money and isn't handled here.
  def voidable?   = draft? || pending_payment_confirmation?

  # A confirmed invoice already moved stock and money, so cancelling it means
  # undoing both (Sales::CancelCustomerInvoiceService). Only while nothing
  # else has built on it: once the courier has it, a voucher has paid it or a
  # credit note points at it, those have to be undone first.
  def cancellable? = confirmed? && cancel_blocked_reason.nil?

  # => i18n key under sales.customer_invoices.errors, or nil when it can go.
  def cancel_blocked_reason
    return :cancel_not_confirmed unless confirmed?
    return :cancel_dispatched if dispatched?
    return :cancel_has_vouchers if payment_vouchers.exists?
    return :cancel_has_credit_notes if credit_notes.where.not(status: "void").exists?
    # Paid by card but we don't know which Paymob payment to give back.
    return :cancel_paid_by_gateway if paid_by_gateway? && storefront_order_request&.paymob_transaction_id.blank?

    nil
  end

  # Paid by card on the website (Paymob). Cancelling gives the card money back
  # first: StorefrontOrders::CancelPaidInvoice.
  def paid_by_gateway? = online? && sales_payment_method&.gateway? == true
  def card_refund_due? = paid_by_gateway? && !storefront_order_request&.money_refunded?
  # Given back, or maybe given back: the goods must not leave.
  def card_refund_started?
    paid_by_gateway? && storefront_order_request.present? &&
      (storefront_order_request.money_refunded? || storefront_order_request.refund_unsettled?)
  end

  # Paid on issue — the customer settled (or will settle) outside of AR, so
  # this sale never becomes a receivable on the customer's own statement.
  def paid_on_issue? = payment_method != ON_ACCOUNT
  def on_account?    = payment_method == ON_ACCOUNT
  def cash?             = payment_method == CASH
  def cash_on_delivery? = payment_method == CASH_ON_DELIVERY
  def online?           = payment_method == ONLINE
  def customer_credit?  = payment_method == CUSTOMER_CREDIT
  def split?            = payment_method == SPLIT

  # ── Several payments (SPLIT) ──────────────────────────────────────────────
  def received_payments_cents = split? ? invoice_payments.select(&:received?).sum(&:amount_cents) : 0
  def pending_payments = split? ? invoice_payments.select(&:pending?) : []

  # What the courier collects at the door: the whole rest for a cash-on-delivery
  # invoice, or a split one's cash-on-delivery payment.
  def cod_collect_cents
    return collect_cents if cash_on_delivery?
    return 0 unless split?

    invoice_payments.select(&:cash_on_delivery?).sum { |payment| payment.amount_cents.to_i }
  end

  def awaiting_cod_dispatch? = confirmed? && !dispatched? && cod_collect_cents.positive?

  # Online payments wait for approval unless their method settles at once
  # (Sales::PaymentMethod#requires_approval — e.g. a card machine).
  def requires_payment_approval? = online? && !covered_by_credit? && (sales_payment_method.nil? || sales_payment_method.requires_approval?)

  # The method (Sales::PaymentMethod#requires_proof_image) wants a payment
  # screenshot before the invoice can be confirmed or sent for approval.
  def payment_proof_required? = online? && !covered_by_credit? && sales_payment_method&.requires_proof_image? == true
  def payment_proof_missing?  = payment_proof_required? && !payment_proof_image.attached?

  # ── Credit first, the rest by the payment method ──────────────────────────
  # The credit part: what a draft would take now, or what was taken (held, while
  # the payment waits for approval).
  def credit_part_cents
    return customer_credit_cents unless draft?
    return 0 unless use_customer_credit? && customer

    # Payments already received pay first; the credit only the rest.
    [customer.available_credit_cents, [total_cents - received_payments_cents, 0].max].min
  end

  # What the payment method itself collects.
  def collect_cents = total_cents - credit_part_cents

  def split_with_credit? = draft? ? use_customer_credit? : customer_credit_cents.positive?

  # When it was last sent for payment approval, from its history.
  def submitted_for_approval_at
    audits.reorder(created_at: :desc)
          .find { |audit| Array(audit.audited_changes["status"]).last == "pending_payment_confirmation" }
          &.created_at || created_at
  end

  # A draft whose whole total the credit pays: nothing left to collect.
  def covered_by_credit? = !split? && draft? && use_customer_credit? && total_cents.positive? && collect_cents.zero?

  def delivery? = fulfillment_method == "delivery"
  def pickup?   = fulfillment_method == "pickup"
  def dispatched? = dispatched_at.present?
  def waiting_for_shipping? = shipping_status == "waiting_for_shipping"
  def shipped?              = shipping_status == "shipped"
  def shipping_completed?   = shipping_status == "shipping_completed"

  # Waybill/tracking can be recorded once the courier has it, and only on a
  # live delivery (pickup has no shipping track).
  def shipping_proof_editable? = confirmed? && (shipped? || shipping_completed?)

  def stage
    confirmed? && shipping_status.present? ? shipping_status : status
  end

  def subtotal_cents
    customer_invoice_lines.reject(&:marked_for_destruction?).sum(&:line_total_cents)
  end

  # Delivery fee actually waived by a promo on this invoice — what the
  # courier is still owed (see Accounting::ShippingCompanyLedgerService#accrue_delivery_fee!)
  # but Bazzar chose not to bill the customer for.
  def waived_delivery_fee_cents
    standard_delivery_fee_cents - delivery_fee_cents
  end

  def discounted? = discount_cents.to_i.positive?

  def balance_due_cents
    total_cents - amount_paid_cents
  end

  # Recompute payment_status from amount_paid vs total. Called after a payment is
  # allocated to this invoice.
  def sync_payment_status!
    new_status = if amount_paid_cents <= 0
                   "unpaid"
                 elsif amount_paid_cents >= total_cents
                   "paid"
                 else
                   "partially_paid"
                 end
    update!(payment_status: new_status) if payment_status != new_status
  end

  def self.ransackable_attributes(_auth_object = nil)
    %w[invoice_number invoice_date status payment_status total_cents customer_id created_at]
  end

  def self.ransackable_associations(_auth_object = nil)
    %w[customer user location]
  end

  private

  # Tell the roles that asked (owner's role × stage grid) when an invoice
  # reaches a new stage. Runs after commit so a rolled-back confirm notifies
  # nobody.
  def notify_stage_entered
    previous_status = saved_changes.key?("status") ? saved_changes["status"].first : status
    previous_shipping = saved_changes.key?("shipping_status") ? saved_changes["shipping_status"].first : shipping_status
    previous_stage = if previously_new_record?
                       nil
                     elsif previous_status == "confirmed" && previous_shipping.present?
                       previous_shipping
                     else
                       previous_status
                     end
    return if previous_stage == stage

    Sales::StageVisibility.notify_stage_entered(self, stage, actor: Current.user)
  end

  # A customer who just bought needs no call tomorrow: a confirmed sale moves
  # their next follow-up to the sale day plus the company cadence
  # (Customer.next_follow_up_date_after) — never earlier than a date the rep
  # already set further out.
  def move_customer_follow_up
    date = Customer.next_follow_up_date_after(invoice_date || Date.current)
    return if date.nil? || customer.nil?
    return if customer.next_follow_up_at.present? && customer.next_follow_up_at >= date

    customer.update_column(:next_follow_up_at, date)
  end

  # Every path into "confirmed" (on account, cash, COD, an approved online
  # payment) starts a delivery's shipping track here, so no confirm branch can
  # forget it. Pickup never gets one.
  def start_shipping_track
    return unless delivery? && shipping_status.nil?
    return unless will_save_change_to_status?(to: "confirmed")

    self.shipping_status = "waiting_for_shipping"
  end

  def default_salesperson
    self.salesperson ||= user
  end

  # Only a draft is edited; a bundle's lines follow the bundle (Sales::BundleLines).
  def sync_bundle_lines
    return unless new_record? || status_in_database == "draft"

    Sales::BundleLines.sync(self)
  end

  # The discount comes off the goods (bundles included), never the delivery
  # fee, and is shared across the lines by their totals so each line knows
  # what was actually paid for it (reports, returns).
  def recalculate_total
    self.discount_cents = computed_discount_cents
    live = customer_invoice_lines.reject(&:marked_for_destruction?)
    shares = Sales::BundleLines.split(discount_cents, live.map { |line| line.line_total_cents.to_i })
    live.zip(shares).each { |line, share| line.discount_share_cents = share }
    self.total_cents = subtotal_cents - discount_cents + delivery_fee_cents
  end

  def computed_discount_cents
    subtotal = subtotal_cents
    return 0 unless subtotal.positive?

    case discount_type
    when "percentage" then [(subtotal * discount_percent.to_d / 100).round, subtotal].min
    when "fixed_amount" then [discount_amount_cents.to_i, subtotal].min
    else 0
    end
  end

  # Keep only the field the chosen type uses; "no discount" clears them all.
  # A blank amount field arrives as nil (money_input), the column is NOT NULL.
  def normalize_discount
    self.discount_type = discount_type.presence
    case discount_type
    when "percentage" then self.discount_amount_cents = 0
    when "fixed_amount" then self.discount_percent = nil
    else
      self.discount_percent = nil
      self.discount_amount_cents = 0
      self.discount_notes = nil
    end
    self.discount_amount_cents ||= 0
  end

  # Only a draft chooses; going back to draft (a rejected payment) frees the
  # credit it was holding.
  def normalize_customer_credit
    self.use_customer_credit = false unless payment_method.in?(CREDIT_SPLIT_METHODS) && !sales_payment_method&.gateway?
    self.customer_credit_cents = 0 if draft?
  end

  def assign_invoice_number
    return if invoice_number.present?

    self.invoice_number = self.class.next_invoice_number(company: company || Current.company)
  end

  def waybill_image_acceptable
    return unless waybill_image.attached?

    blob = waybill_image.blob
    errors.add(:waybill_image, :invalid_image_type) unless WAYBILL_IMAGE_CONTENT_TYPES.include?(blob.content_type)
    errors.add(:waybill_image, :image_too_large) if blob.byte_size > WAYBILL_IMAGE_MAX_SIZE
  end

  def shipping_company_required_for_delivery
    return unless delivery?

    errors.add(:shipping_company, :blank) if shipping_company.blank?
  end

  def sales_payment_method_required_for_online
    return unless online?

    errors.add(:sales_payment_method, :blank) if sales_payment_method.blank?
  end

  # Money received sits on this customer's account, held for this invoice.
  def received_payments_keep_customer_and_method
    return unless customer_id_changed? || payment_method_changed?
    return unless CustomerInvoicePayment.received.exists?(customer_invoice_id: id)

    errors.add(:base, I18n.t("sales.customer_invoices.errors.received_payments_keep_invoice"))
  end

  # The form keeps the payment rows it was sent with; another method has none.
  # A split invoice's methods are on its payments, so it keeps none itself: the
  # one left from an earlier choice would show it to that method's approver.
  def drop_payments_unless_split
    self.sales_payment_method = nil if split?
    return if split? || !(invoice_payments.loaded? || payment_method_changed?)

    invoice_payments.to_a.each { |payment| payment.persisted? ? payment.mark_for_destruction : invoice_payments.delete(payment) }
  end

  def delivery_fee_within_standard
    return if delivery_fee_cents.to_i <= standard_delivery_fee_cents.to_i

    errors.add(:delivery_fee_cents, :greater_than_standard, message: "can't exceed the standard delivery fee")
  end

  # A blank delivery-fee input (the form's money_input setter turns "" into
  # nil) means "leave it at 0", not "no value" — nil would fail the
  # numericality validation and the DB's NOT NULL constraint.
  def default_blank_delivery_fees
    self.delivery_fee_cents ||= 0
    self.standard_delivery_fee_cents ||= 0
  end

  # Pickup orders never carry a delivery fee — a fulfillment-method switch
  # (pickup → delivery → pickup) must not leave a stale fee behind.
  def zero_delivery_fees_for_pickup
    return unless pickup?

    self.delivery_fee_cents = 0
    self.standard_delivery_fee_cents = 0
  end

  # The invoice keeps its own copy of where it was shipped: a later change to
  # the customer's addresses must not rewrite an old invoice. Pickup has no
  # address; a delivery left blank takes the customer's default one.
  def resolve_delivery_address
    if pickup?
      self.delivery_address = nil
    elsif delivery_address.blank? && customer
      self.delivery_address = customer.default_address&.address
    end
  end

  def save_delivery_address_to_customer
    return unless save_address_to_customer && delivery? && delivery_address.present? && customer
    return if customer.addresses.any? { |a| a.address.to_s.squish == delivery_address.squish }

    customer.addresses.create!(address: delivery_address)
    customer.addresses.reset
  end
end
