# frozen_string_literal: true

class Order < ApplicationRecord
  include AASM
  include Tenantable

  STATUSES = %w[draft submitted in_progress ready completed cancelled].freeze
  # The two states an order can be left in. Everything else is someone's unfinished
  # business, and a cashier cannot close a shift while any of it is theirs.
  FINAL_STATUSES = %w[completed cancelled].freeze
  # Placed and on its way: in the kitchen, not yet handed over or voided.
  PLACED_STATUSES = %w[submitted in_progress ready].freeze
  ORDER_TYPES = %w[delivery pickup table].freeze
  # Where the order was keyed in: the register, the offline register (synced
  # later), or a customer's self-order from the public menu.
  SOURCES = %w[pos offline online call_center].freeze
  # Why a pickup or dine-in order went out with no customer, when its branch asks
  # for one (Location#customer_mode_for "prompt"). Skip on the phone popup records
  # "skipped" in one press; the other three come from the older two-step popup and
  # stay valid for the orders that carry them.
  CUSTOMER_SKIP_REASONS = %w[skipped refused in_a_hurry other].freeze

  # Advisory-lock namespace, so order numbering can never contend with another
  # part of the app that reaches for an advisory lock of its own.
  ORDER_NUMBER_LOCK_NAMESPACE = 8_301
  TABLE_LOCK_NAMESPACE = 8_302

  # Refunds are not deducted: a refunded payment settled the order when it was
  # taken, and re-opening a balance for it would send the cashier chasing money
  # the customer has already been given back. That includes a payment refunded in
  # full — its status is "refunded", and leaving it out made a fully refunded order
  # look as if it still owed its whole total.
  SETTLING_PAYMENT_STATUSES = %w[completed partially_refunded refunded].freeze

  BALANCE_DUE_SQL = <<~SQL.squish.freeze
    orders.total_cents > COALESCE((
      SELECT SUM(payments.amount_cents)
      FROM payments
      WHERE payments.order_id = orders.id
      AND payments.status IN ('completed', 'partially_refunded', 'refunded')
    ), 0)
  SQL

  belongs_to :customer, optional: true
  include RestoresCustomer
  include DeliveryFeeDiscount
  include OrderStages
  belongs_to :user
  belongs_to :location, optional: true
  belongs_to :workstation, optional: true
  belongs_to :staff_meal_user, class_name: "User", optional: true
  belongs_to :unlocked_for_edit_by, class_name: "User", optional: true
  # The drawer the delivery fee was paid out of to the driver — see #apply_delivery_fee!.
  belongs_to :delivery_fee_drawer_session, class_name: "CashDrawerSession", optional: true
  # The branch delivery area picked for this order (POS dropdown or an accepted
  # online request). A record of the choice only: the fee is copied onto
  # delivery_fee_cents, and the cashier may change it.
  belongs_to :delivery_area, optional: true
  has_many :order_items, dependent: :destroy
  has_many :order_discounts, dependent: :destroy
  has_one :cashier_discount, -> { cashier }, class_name: "OrderDiscount", inverse_of: :order
  has_many :payments, dependent: :destroy
  has_many :order_events, dependent: :destroy
  has_many :upsell_events, dependent: :delete_all
  has_many :receipt_logs, dependent: :destroy
  has_many :print_logs, dependent: :destroy
  has_many :loyalty_transactions, dependent: :nullify

  monetize :subtotal_cents, allow_nil: true
  monetize :discount_cents, allow_nil: false
  monetize :tax_cents, allow_nil: true
  monetize :tip_cents, allow_nil: false
  monetize :delivery_fee_cents, allow_nil: false
  monetize :total_cents, allow_nil: true

  # A draft has no number yet: it takes the next one when it is placed or paid
  # (the submit event), so the daily count follows the order the kitchen gets
  # orders in, not the order cashiers started building them.
  validates :order_number, presence: true, unless: :unnumbered?
  validates :order_number, uniqueness: { scope: %i[company_id location_id business_date] }, allow_nil: true
  validates :order_type, presence: true, inclusion: { in: ORDER_TYPES }
  validates :source, inclusion: { in: SOURCES }
  validates :delivery_fee_cents, numericality: { only_integer: true, greater_than_or_equal_to: 0 }
  validates :customer_skip_reason, inclusion: { in: CUSTOMER_SKIP_REASONS }, allow_nil: true

  before_validation :assign_business_date, on: :create
  before_validation :assign_order_number, unless: :unnumbered?
  before_save :drop_delivery_discount_with_area
  before_save :clear_fulfillment_fields_for_type
  before_save :default_placed_at
  validate :table_must_be_free, if: :table_slot_changed?, unless: :allow_table_clash
  validate :delivery_area_belongs_to_branch, if: :delivery_area_id_changed?

  # Set only by Orders::SyncOfflineOrderService. An order rung up while the
  # internet was down has already been paid for and sent to the kitchen, so a
  # table taken in the meantime cannot refuse it; the clash is flagged instead.
  attr_accessor :allow_table_clash
  before_create :generate_receipt_token

  aasm column: :status do
    state :draft, initial: true
    state :submitted
    state :in_progress
    state :ready
    state :completed
    state :cancelled

    event :submit do
      transitions from: :draft, to: :submitted
      before do
        self.placed_at ||= Time.current
        # The order belongs to the day it was placed on, so its number and its
        # business date both come from that day, not from when the cart opened.
        self.business_date = BusinessDay.for(placed_at, location: location)
        assign_order_number
      end
      after do
        Tax::CalculateService.call(self)
        broadcast_to_kds
      end
    end

    event :start_prep do
      transitions from: :submitted, to: :in_progress
      before { |*args| stamp_stage("prep_started", args.first.is_a?(Hash) ? args.first[:by] : nil) }
      after { broadcast_to_kds }
    end

    event :mark_ready do
      transitions from: :in_progress, to: :ready
      before { |*args| stamp_stage("ready", args.first.is_a?(Hash) ? args.first[:by] : nil) }
      after { broadcast_to_kds }
    end

    # A ready order whose items were changed: there is something to cook again, and
    # the kitchen screen only shows what is not ready.
    event :return_to_kitchen do
      transitions from: :ready, to: :in_progress
      before { assign_attributes(ready_at: nil, ready_by_id: nil) }
    end

    event :complete do
      transitions from: %i[ready submitted in_progress], to: :completed
      before { |*args| stamp_stage("completed", args.first.is_a?(Hash) ? args.first[:by] : nil) }
      after do
        # No receipt here. The customer gets theirs when they pay, which is no
        # longer the same moment as this one.
        Loyalty::AwardPointsJob.perform_later(id)
        Inventory::DeductStockService.new(self).call
        AuditLogEntry.record!(action: "order.complete", record: self, user: user)
        # Completed before the kitchen pressed Ready: take it off their screen. Last,
        # so it is saved by the time the screen asks.
        broadcast_to_kds unless aasm.from_state == :ready
      end
    end

    # Ready is cancellable too: a customer can walk away while the food waits on
    # the pass. Missing it here made a void of a ready order silently do nothing.
    event :cancel do
      transitions from: %i[draft submitted in_progress ready], to: :cancelled
      # A completed order can be voided too, paid or not: Orders::VoidService refunds
      # what was paid and UndoCompletionService puts stock, loyalty and the day back.
      transitions from: :completed, to: :cancelled
      after do |*args|
        if aasm.from_state == :completed
          voided_by = args.first.is_a?(Hash) ? args.first[:by] : nil
          Orders::UndoCompletionService.call(self, user: voided_by || user)
        end
        AuditLogEntry.record!(action: "order.void", record: self, user: user)
        broadcast_to_kds
      end
    end
  end

  scope :open_drafts, -> { where(status: "draft") }
  HAS_ITEMS_SQL = "EXISTS (SELECT 1 FROM order_items WHERE order_items.order_id = orders.id)"
  # A cart that was saved but never got an item. Orders::DiscardEmptyDraftService
  # deletes these; until it does, the cashier's lists leave them out.
  scope :empty_drafts, -> {
    where(status: "draft", unlocked_for_edit_at: nil)
      .where.not(HAS_ITEMS_SQL)
      .where.not("EXISTS (SELECT 1 FROM payments WHERE payments.order_id = orders.id)")
  }
  scope :without_empty_drafts, -> {
    where("orders.status <> 'draft' OR orders.unlocked_for_edit_at IS NOT NULL OR #{HAS_ITEMS_SQL} " \
          "OR EXISTS (SELECT 1 FROM payments WHERE payments.order_id = orders.id)")
  }
  # What the register's cart may hold: a draft, or a placed order unlocked for edit.
  scope :cart_editable, -> {
    where(status: "draft")
      .or(where(status: PLACED_STATUSES).where.not(unlocked_for_edit_at: nil))
  }
  # Orders still owed an ending. Drafts count — a cart with food in it is a sale
  # someone started — but an empty cart does not: there is nothing in it to finish.
  scope :not_finalized, -> {
    where.not(status: FINAL_STATUSES)
      .where("EXISTS (SELECT 1 FROM order_items WHERE order_items.order_id = orders.id)")
      .order(created_at: :asc)
  }
  # A table is busy from the first item until its order is completed or cancelled.
  # Only meaningful at branches with table service on; see Location#table_service.
  scope :open_table_orders, -> { not_finalized.where(order_type: "table").where.not(table_number: [nil, ""]) }
  # The orders actually holding a table at this branch. Where the branch frees tables
  # on payment (Location#free_table_on_payment, the default), a fully paid order lets
  # its table go even though it is not completed yet: the kitchen and the cashier's
  # lists still carry it, the floor plan does not. Same "fully paid" test as
  # #fully_paid?, except a zero total never frees a table — nothing was paid.
  # Derived rather than stored, so every way money arrives (register, bulk collect,
  # offline sync) frees the table, and an order that owes again holds it again.
  scope :holding_tables, ->(location) {
    scope = open_table_orders.where(location_id: location.id)
    next scope unless location.free_table_on_payment?

    scope.where("orders.total_cents IS NULL OR orders.total_cents <= 0 OR #{BALANCE_DUE_SQL}")
  }
  # What the kitchen still has to cook. A ready order is the cashier's to hand over.
  scope :kitchen_queue, -> { where(status: %w[submitted in_progress]) }
  scope :awaiting_payment, -> {
    where.not(status: %w[draft cancelled]).order(created_at: :desc)
  }
  # The business day an order belongs to is its business_date: the branch's
  # operating day when it was placed (a draft carries the day it was opened
  # until then). Not a clock range: a manual-day branch stays on its day until
  # someone advances it, whatever the clock says. The hour within the day comes
  # from placed_at.
  scope :on_date, ->(date) { where(business_date: date) }
  # Today: every branch on its own current business day, which can differ between
  # branches (own start hour, or a manual day nobody has advanced yet).
  scope :on_current_business_day, -> {
    company_day = BusinessDay.today
    ids_by_day = Location.all.group_by { |l| BusinessDay.current_date(location: l) }.except(company_day)
                         .transform_values { |locations| locations.map(&:id) }
    off_day_ids = ids_by_day.values.flatten
    company = where(business_date: company_day)
    company = company.where.not(location_id: off_day_ids).or(company.where(location_id: nil)) if off_day_ids.any?
    ids_by_day.reduce(company) { |all, (day, ids)| all.or(where(business_date: day, location_id: ids)) }
  }
  scope :on_business_days, ->(from, to) { where(business_date: from.to_date..to.to_date) }
  scope :completed, -> { where(status: "completed") }
  scope :open_orders, -> { where(status: %w[submitted in_progress ready]) }
  scope :unpaid, -> {
    where.not(status: %w[draft cancelled]).where(BALANCE_DUE_SQL)
  }
  # Everything still owed money, drafts included. A part-paid cart and an order
  # rung up to be settled later are both draft — leaving drafts out hid them from
  # the only screen that exists to collect on them. Orders with no lines are still
  # excluded: an empty cart owes nothing.
  scope :not_fully_paid, -> {
    where.not(status: "cancelled")
      .where("EXISTS (SELECT 1 FROM order_items WHERE order_items.order_id = orders.id)")
      .where(BALANCE_DUE_SQL)
      .order(created_at: :desc)
  }

  # { "5" => order } for every busy table at the branch: the oldest open order on it.
  def self.busy_tables(location)
    table_orders(location).transform_values(&:first)
  end

  # { "5" => [order, ...] } for every busy table at the branch, oldest first.
  # Normally one per table; two only when an offline order synced onto a table
  # someone else had taken while the internet was down.
  def self.table_orders(location)
    return {} unless location&.table_service?

    holding_tables(location).includes(:user, :order_items).group_by { |order| order.table_number.to_s }
  end

  def self.ransackable_attributes(_auth_object = nil)
    %w[status order_number order_type source created_at user_id customer_id total_cents subtotal_cents
       location_id delivery_area_id business_date]
  end

  def self.ransackable_associations(_auth_object = nil)
    %w[user customer]
  end

  def recalculate_totals!
    order_items.reset
    # A separate, freshly loaded relation with the modifiers preloaded: one query
    # for all lines instead of one per line, and nothing preloaded is left on the
    # order for later code to read stale.
    subtotal = order_items.includes(:order_item_modifiers).sum(&:line_total_cents)
    Promos::SyncCheapestFree.call(self)
    cashier_discount = refresh_cashier_discount!(subtotal)
    self.subtotal_cents = subtotal
    apply_discount_and_tax!
    round_discounted_total!(cashier_discount) if cashier_discount
    save!
  end

  # What a cashier discount is taken from: the items, after their promos and
  # any coupon.
  def cashier_discount_base_cents(subtotal = subtotal_cents)
    [subtotal.to_i - order_discounts.not_cashier.sum(:amount_cents), 0].max
  end

  # A cashier discount can be given, changed or taken off until money reaches
  # the order: after that the total is what the customer was charged.
  def cashier_discount_editable?
    !FINAL_STATUSES.include?(status) && never_paid?
  end

  # The receipt's discount line names the percentage when the order's only
  # discount is a cashier percentage. It is what was really taken off, so a
  # total rounded down in the customer's favour shows the larger share
  # (25% of 130.00 rounded to 95.00 reads 26.9%).
  def discount_percent_label
    cd = cashier_discount
    return unless cd&.percentage? && cd.amount_cents == discount_cents && cd.amount_cents.positive?

    base = cashier_discount_base_cents
    return format("%g", cd.percent) if cd.rounding_cents.zero? || base.zero?

    format("%g", (cd.amount_cents * 100.0 / base).round(1))
  end

  # "Discount", or "Discount (10%)" when the discount is one cashier percentage.
  def discount_label(key = "order.labels.discount")
    pct = discount_percent_label
    pct ? "#{I18n.t(key)} (#{pct}%)" : I18n.t(key)
  end

  def paid_cents
    payments.where(status: %w[completed partially_refunded]).sum(:amount_cents)
  end

  # Money taken on this order and not yet given back — what a refund can still return.
  def refundable_cents
    payments.where(status: %w[completed partially_refunded])
            .sum(Arel.sql("payments.amount_cents - payments.refunded_amount_cents")).to_i
  end

  # Money still held on this order that a drawer already counted took in. Refunding
  # it would write the refund onto that payment and quietly lower the closed
  # drawer's expected cash after its count and safe deposit, while the cash really
  # leaves whichever drawer is open now. So the register refuses to void it; that
  # is for the admin side.
  def paid_in_closed_drawer?
    closed_drawer_refundable_cents.positive?
  end

  # The part of refundable_cents a closed drawer took in. A void refunds it by a
  # payment voucher from a treasury the admin picks, not on the payment itself.
  def closed_drawer_refundable_cents
    payments.where(status: %w[completed partially_refunded])
            .joins(:cash_drawer_session)
            .where.not(cash_drawer_sessions: { status: "open" })
            .sum(Arel.sql("payments.amount_cents - payments.refunded_amount_cents")).to_i
  end

  # The delivery fee the driver kept out of the cash a drawer took for this order.
  # The drawer never held it, so there is none of it to give back: a driver
  # returning the order gets the food money they handed in. A wallet payment is
  # different, its whole amount reached the restaurant.
  def driver_fee_kept_cents
    return 0 if delivery_fee_drawer_session_id.nil?

    cash_kept = payments.where(status: %w[completed partially_refunded], payment_method: "cash",
                               cash_drawer_session_id: delivery_fee_drawer_session_id)
                        .sum(Arel.sql("payments.amount_cents - payments.refunded_amount_cents")).to_i
    [standard_delivery_fee_cents, cash_kept].min
  end

  # The money a void really hands back, whichever drawer took it.
  def void_refund_cents
    refundable_cents - driver_fee_kept_cents
  end

  def closed_drawer_driver_fee_cents
    delivery_fee_drawer_session.nil? || delivery_fee_drawer_session.open? ? 0 : driver_fee_kept_cents
  end

  # What a void really hands back for money a closed drawer took in.
  def closed_drawer_refund_cents
    closed_drawer_refundable_cents - closed_drawer_driver_fee_cents
  end

  # Payment vouchers that refunded this order's closed-drawer money on a void.
  def refund_vouchers
    Voucher.active.where(id: PaymentAllocation.where(settles: self, payment_type: "Voucher").select(:payment_id))
  end

  # The treasury a closed drawer's cash for this order ended up in — the obvious
  # place to refund it from.
  def suggested_refund_treasury
    session = CashDrawerSession.where(id: payments.select(:cash_drawer_session_id))
                               .where.not(status: "open").order(:updated_at).last
    session&.deposit_treasury || session&.treasury
  end

  # What the customer has paid toward this bill, refunds or not. This — not
  # paid_cents, which is the money actually kept — decides whether anything is owed.
  def settled_cents
    # Lists preload payments; use them rather than one query per row.
    if payments.loaded?
      return payments.select { |payment| SETTLING_PAYMENT_STATUSES.include?(payment.status) }.sum(&:amount_cents)
    end

    payments.where(status: SETTLING_PAYMENT_STATUSES).sum(:amount_cents)
  end

  def fully_paid?
    total_cents.present? && settled_cents >= total_cents
  end

  # No payment ever reached this order. Failed attempts don't count; a pending or
  # refunded one does, because money moved (or may yet), and that is a refund's job.
  def never_paid?
    # The orders list preloads payments; use them rather than one query per row.
    return payments.none? { |p| p.status != "failed" } if payments.loaded?

    payments.where.not(status: "failed").none?
  end

  # Placing an order locks its items. A manager's PIN reopens it in the register
  # (editing_placed?) until it is placed again. Only an order nobody has paid
  # anything on can be reopened: changing a paid order is a refund's job.
  # Saved but never given an item: see Orders::DiscardEmptyDraftService. Uses the
  # loaded associations when the caller preloaded them (admin list).
  def empty_draft?
    draft? && unlocked_for_edit_at.nil? && order_items.none? && payments.none?
  end

  def editing_placed?
    unlocked_for_edit_at.present? && PLACED_STATUSES.include?(status)
  end

  # Items, notes and discounts can change in the register.
  def items_editable?
    draft? || editing_placed?
  end

  def unlockable_for_edit?
    PLACED_STATUSES.include?(status) && !editing_placed? && never_paid?
  end

  # At a branch with add_only_edits_without_pin, an order is reopened without the
  # PIN and its placed basket is saved here. "Update order" then asks for the PIN
  # only if edit_reduces_items?. Grouped by item (menu item or combo), so a line
  # merged, split or re-made by the cart still compares to what was placed.
  def edit_basket_snapshot
    order_items.includes(:order_item_modifiers).each_with_object({}) do |item, basket|
      key = item.menu_item_id ? "menu_item:#{item.menu_item_id}" : "combo:#{item.combo_id}"
      entry = basket[key] ||= { "quantity" => 0, "value_cents" => 0 }
      entry["quantity"] += item.quantity
      entry["value_cents"] += (item.unit_price_cents + item.modifier_total_cents) * item.quantity
    end
  end

  # True when, against the basket saved at reopening, an item has gone, its
  # quantity went down, or its choices made it cheaper (before promos and
  # discounts, which cashiers may change freely). Adding items, raising a
  # quantity, or a choice that costs the same or more is not a reduction.
  # Always false for an order reopened with the PIN (no baseline).
  def edit_reduces_items?
    return false unless editing_placed? && edit_baseline.present?

    now = edit_basket_snapshot
    edit_baseline.any? do |key, placed|
      current = now[key] || { "quantity" => 0, "value_cents" => 0 }
      current["quantity"] < placed["quantity"].to_i || current["value_cents"] < placed["value_cents"].to_i
    end
  end

  def amount_due_cents
    [(total_cents || 0) - settled_cents, 0].max
  end

  def delivery?
    order_type == "delivery"
  end

  # Delivery fees vary too much to price in advance, so the cashier types this
  # order's fee when collecting payment. It is fixed once any money is taken:
  # moving it afterwards would shift a total that payments were counted against.
  def delivery_fee_editable?
    delivery? && settled_cents.zero?
  end

  # The one rule for reading a typed delivery fee (pounds) from a form: nil when
  # the field was not sent at all, blank counts as free delivery (0).
  def self.delivery_fee_cents_from(raw)
    return nil if raw.nil?

    (raw.to_s.strip.presence.to_f * 100).round
  end

  # The customer pays the fee with the order, but it is the driver's money, not
  # the restaurant's. On a cash order the driver keeps it out of what they
  # collected; on an InstaPay / Vodafone Cash order the cashier hands it over from
  # the drawer. Either way the drawer that takes the first payment ends up short
  # by the fee, so it is recorded as paid out of that drawer when the payment is
  # taken (Payment#charge_delivery_fee_to_drawer, read by
  # Accounting::SessionSalesSummary#driver_payout_cents). The fee can be saved
  # ahead of any payment, so an order out for delivery shows its full amount due.
  #
  # Under an area's offer the customer pays less but the driver is still paid the
  # whole fee (#standard_delivery_fee_cents); the restaurant covers the rest.
  # discount_cents: what the offer took off, when already promised (an online
  # order). Otherwise it is read from the order's area: only the area's own offer
  # price counts, any other typed fee is simply the fee. Saving the same fee again
  # keeps the offer, even if it has ended since.
  #
  # Returns false when the fee can no longer be changed (see above).
  def apply_delivery_fee!(cents, discount_cents: nil)
    return false unless delivery_fee_editable?

    discount_cents ||= if cents == delivery_fee_cents && delivery_fee_discount_cents.positive?
      delivery_fee_discount_cents
    else
      delivery_area&.discount_behind(cents).to_i
    end
    return true if cents == delivery_fee_cents && discount_cents == delivery_fee_discount_cents

    self.delivery_fee_discount_cents = discount_cents
    self.delivery_fee_cents = cents
    recalculate_totals!
    true
  end

  def pickup?
    order_type == "pickup"
  end

  def table?
    order_type == "table"
  end

  # How this order's branch asks for the customer (Location::CUSTOMER_MODES);
  # "off" for delivery, which has its own rules.
  def customer_mode
    location&.customer_mode_for(order_type) || "off"
  end

  # A register order whose branch asks for the customer ("prompt" or "required")
  # and that has none yet — nor, under "prompt", a skip. The phone popup opens by
  # itself for it, and the server holds it back (#needs_customer_before_place?,
  # #needs_customer_before_payment?). Offline, online and call-center orders bring
  # their own customer details and are never held up.
  def customer_prompt_pending?
    return false unless source == "pos" && customer_id.nil?

    case customer_mode
    when "required" then true
    when "prompt" then customer_skip_reason.blank?
    else false
    end
  end

  # Pickup asks when the order is first placed (Orders::SubmitService); dine-in
  # never does, so a table order goes to the kitchen at once and is asked at the bill.
  def needs_customer_before_place?
    pickup? && draft? && customer_prompt_pending?
  end

  # Both ask before money is taken (Pos::PaymentsController#require_submittable_order!).
  def needs_customer_before_payment?
    customer_prompt_pending?
  end

  # Skip is offered only under "prompt"; "required" has none.
  def customer_skippable?
    customer_mode == "prompt"
  end

  # A customer can still be linked to an order with none until the drawer that
  # took its money is closed — at the door, after paying, or later in the shift
  # (Pos::OrdersController#link_customer). A closed drawer's orders are settled.
  def customer_linkable?
    return false if cancelled? || customer_id.present? || delivery?

    !payments.joins(:cash_drawer_session).where.not(cash_drawer_sessions: { status: "open" }).exists?
  end

  # How long a printed receipt's QR stays good for (ReceiptsController#claim).
  RECEIPT_CLAIM_WINDOW = 7.days

  # The printed receipt carries a QR the guest scans to link the order to their
  # phone (Escpos::ReceiptBuilder), at a branch that turned it on.
  def receipt_claim_offered?
    !cancelled? && !delivery? && customer_id.nil? && !!location&.receipt_claim_qr?
  end

  # The guest can still claim it from the online receipt: offered, and no older
  # than the window. Unlike the cashier's link, a closed drawer does not stop it.
  def receipt_claimable?
    receipt_claim_offered? && !receipt_claim_expired?
  end

  def receipt_claim_expired?
    (placed_at || created_at) < RECEIPT_CLAIM_WINDOW.ago
  end

  # A register delivery order with no delivery area, at a branch that makes the
  # area compulsory (Location#require_delivery_area) and has areas to pick from:
  # it cannot be placed or charged until the cashier picks one
  # (Orders::SubmitService.validate_fulfillment!, Pos::PaymentsController).
  # Register orders only: online and call-center requests already require an
  # area when they are sent, and offline orders (taken during an outage) are
  # never held up by it — they are synced as they are.
  def needs_delivery_area?
    delivery? && delivery_area_id.nil? && source == "pos" &&
      location&.require_delivery_area? && location.delivery_areas.active.exists?
  end

  def customer_skip_reason_label
    return if customer_skip_reason.blank?

    I18n.t("order.customer_skip_reasons.#{customer_skip_reason}")
  end

  def order_type_label
    I18n.t("order.types.#{order_type}", default: order_type.humanize)
  end

  def fulfillment_summary
    case order_type
    when "table"
      if table_number.present?
        I18n.t("order.fulfillment.table_number", number: table_number)
      else
        I18n.t("order.fulfillment.table")
      end
    when "delivery"
      I18n.t("order.fulfillment.delivery")
    else
      I18n.t("order.fulfillment.pickup")
    end
  end

  # The other open order holding this order's table, or nil. Public because an empty
  # cart doesn't hold its table: the first item added has to ask again.
  def table_conflict
    return unless table? && table_number.present? && location&.table_service?
    return if FINAL_STATUSES.include?(status)

    lock_table!
    Order.holding_tables(location).where(table_number: table_number.to_s).where.not(id: id).first
  end

  # A draft has no number yet, and a draft cancelled before it was ever placed
  # never needs one.
  def unnumbered?
    draft? || (cancelled? && order_number.blank?)
  end

  # For screens that can show a draft, which has no number until it is placed.
  def display_number
    order_number.presence || I18n.t("order.labels.draft_number")
  end

  # The time printed on receipts and kitchen tickets: when the order was
  # placed (sent to the kitchen), not when its draft was first opened. A draft
  # left open for hours would otherwise print a misleadingly old time.
  def ticket_time
    placed_at || created_at
  end

  # "#12" once placed, "Draft" before — for messages that point at an order.
  def display_reference
    order_number.present? ? "##{order_number}" : display_number
  end

  def broadcast_to_kds
    Turbo::StreamsChannel.broadcast_refresh_to("kitchen_#{company_id}")
  end

  private

  # Keeps a cashier discount in step with the items while the order is open:
  # a percentage follows the new base; an amount is capped at the base and, when
  # it went on without the PIN, at the company's limit (so taking items off
  # cannot push it over). Once money reaches the order it is left alone.
  # Returns the cashier discount when it may still change (the order is unpaid),
  # so recalculate_totals! can round the total after it.
  def refresh_cashier_discount!(subtotal)
    cd = order_discounts.cashier.first
    return unless cd && cashier_discount_editable?

    base = cashier_discount_base_cents(subtotal)
    amount =
      if cd.percentage?
        (base * cd.percent / 100).round
      else
        cap = cd.pin_approved? ? base : (base * Setting.pos_discount_max_percent / 100).floor
        [cd.requested_amount_cents.to_i, base, cap].min
      end
    cd.update!(amount_cents: amount, rounding_cents: 0) if amount != cd.amount_cents || cd.rounding_cents != 0
    cd
  end

  def apply_discount_and_tax!
    self.discount_cents = order_discounts.sum(:amount_cents)
    Tax::CalculateService.call(self)
    self.total_cents = (subtotal_cents || 0) - discount_cents + (tax_cents || 0) + tip_cents + delivery_fee_cents
  end

  # A discounted order's total goes to the company's rounding step, in the
  # direction Settings picks: down in the customer's favour (97.50 -> 95.00 at a
  # step of 5, the discount grows), up in the company's (97.50 -> 100.00, the
  # discount shrinks, never below nothing), or to the nearest step (a tie goes
  # down). Tax is taken after discounts, so a few passes settle it, and the
  # total never ends above the step.
  def round_discounted_total!(cd)
    step = Setting.pos_discount_rounding_cents
    return if step <= 0 || cd.amount_cents <= 0

    target = rounding_target(total_cents, step, Setting.pos_discount_rounding_direction)
    return if total_cents == target

    unrounded = cd.amount_cents
    lo, hi = target < total_cents ? [unrounded, cashier_discount_base_cents(subtotal_cents)] : [0, unrounded]
    amount = unrounded
    5.times do
      amount = (amount + total_cents - target).clamp(lo, hi)
      cd.update!(amount_cents: amount)
      apply_discount_and_tax!
      break if total_cents == target
    end
    if total_cents > target # tax rounding left a cent or two over: settle below
      cd.update!(amount_cents: (amount + total_cents - target).clamp(lo, hi))
      apply_discount_and_tax!
    end
    cd.update!(rounding_cents: cd.amount_cents - unrounded)
  end

  def rounding_target(total, step, direction)
    below = (total / step) * step
    return below if below == total

    case direction
    when "up" then below + step
    when "nearest" then (total - below) * 2 > step ? below + step : below
    else below
    end
  end

  # Every order past draft has a placed_at: the reports bucket sales by it. The
  # submit event sets it; an order written straight into a later status (an
  # import, a fixture) takes the time it was rung up.
  def default_placed_at
    return if draft? || placed_at.present?

    self.placed_at = created_at || Time.current
  end

  def assign_business_date
    self.business_date ||= BusinessDay.for(placed_at || created_at || Time.current, location: location)
  end

  # Numbers restart at 1 for each branch every business day, so a cashier can read
  # their own count off the ticket.
  #
  # The lock is an advisory one on the branch-day rather than a row lock on the
  # highest order: two registers reading the same maximum before either has
  # committed is exactly the race that hands both of them the same number, and no
  # lock on an existing row prevents it. It is released when the transaction ends.
  def assign_order_number
    return if order_number.present?

    lock_branch_day!
    last = Order.unscoped
                .where(company_id: company_id, location_id: location_id, business_date: business_date)
                .where("order_number ~ '^[0-9]+$'")
                .order(Arel.sql("order_number::integer DESC"))
                .limit(1)
                .pick(:order_number)
    self.order_number = (last.to_i + 1).to_s
  end

  def lock_branch_day!
    key = Zlib.crc32("#{company_id}:#{location_id}:#{business_date}")
    key -= 2**32 if key >= 2**31 # pg_advisory_xact_lock takes a signed int4
    self.class.connection.execute(
      "SELECT pg_advisory_xact_lock(#{ORDER_NUMBER_LOCK_NAMESPACE}, #{key})"
    )
  end

  def table_slot_changed?
    new_record? || will_save_change_to_table_number? || will_save_change_to_order_type? || will_save_change_to_location_id?
  end

  def table_must_be_free
    other = table_conflict
    return unless other

    errors.add(:table_number, I18n.t("order.errors.table_busy", table: table_number, number: other.display_reference))
  end

  # Two registers claiming the same free table at the same moment would both pass
  # the check; serialising on the table closes that. Released when the transaction ends.
  def lock_table!
    key = Zlib.crc32("#{location_id}:#{table_number}")
    key -= 2**32 if key >= 2**31
    self.class.connection.execute("SELECT pg_advisory_xact_lock(#{TABLE_LOCK_NAMESPACE}, #{key})")
  end

  def generate_receipt_token
    self.receipt_token ||= SecureRandom.urlsafe_base64(16)
  end

  def delivery_area_belongs_to_branch
    return if delivery_area_id.nil?
    return if delivery_area && delivery_area.location_id == location_id

    errors.add(:delivery_area, :invalid)
  end

  # The offer belongs to the area it came from; #apply_delivery_fee! reads the new
  # area's. Once money is taken the area is only a record, and the fee stands.
  def drop_delivery_discount_with_area
    return unless persisted? && delivery_area_id_changed? && !delivery_fee_discount_cents_changed?

    self.delivery_fee_discount_cents = 0 if delivery_fee_editable?
  end

  def clear_fulfillment_fields_for_type
    self.table_number = nil unless table?
    # A skip reason only means something on a customer-less pickup or dine-in order.
    self.customer_skip_reason = nil if customer_id.present? || delivery?
    return if delivery?

    self.delivery_address = nil
    self.delivery_area_id = nil
    self.picked_up_at = self.picked_up_by_id = self.delivered_at = self.delivered_by_id = nil
    self.delivery_fee_discount_cents = 0
    # An order switched away from delivery stops owing its fee. The total is
    # adjusted here rather than recalculated, since this runs inside a save.
    if delivery_fee_cents.positive?
      self.total_cents = total_cents.to_i - delivery_fee_cents
      self.delivery_fee_cents = 0
      self.delivery_fee_drawer_session_id = nil
    end
  end
end
