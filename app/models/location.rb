# frozen_string_literal: true

class Location < ApplicationRecord
  include Tenantable
  include HasOnlinePrepTime
  include HasReceiptLogo
  include MoneyInputs

  TYPES = %w[central_kitchen branch].freeze
  # How many cards the "Most sold" row holds: pinned items first, the rest filled
  # in from sales (Menus::TopSellerRow).
  TOP_SELLERS_ROW_SIZE = 10
  # A drawer over/short larger than this alerts owners, managers and accountants at close (1,000 EGP).
  DEFAULT_CASH_VARIANCE_ALERT_CENTS = 100_000
  DEFAULT_FOOD_COST_TARGET_PCT = 30
  # How the register asks for the customer on pickup and dine-in orders (delivery
  # always needs one): off — nothing; optional — a Customer phone button and the
  # F6 key, never in the way; prompt — the phone popup opens by itself (pickup on
  # Place or Charge, dine-in on Charge) and Skip goes on in one press; required —
  # the popup has no Skip, and the order is not placed or charged without one.
  CUSTOMER_MODES = %w[off optional prompt required].freeze
  CUSTOMER_MODE_ORDER_TYPES = %w[pickup table].freeze

  # Records that are history: a location holding any of them cannot be deleted
  # until they move to another one (Locations::Merge moves everything listed).
  HISTORY_ASSOCIATIONS = %i[
    journal_entries expenses incomes vouchers fixed_assets
    orders cash_drawer_sessions digital_wallet_day_closes upsell_events
    online_order_requests storefront_order_requests
    customer_invoices credit_notes vendor_invoices vendor_credit_notes import_shipments
    stock_batches stock_adjustments stock_takes manufacturing_runs
    outgoing_stock_transfers incoming_stock_transfers sourced_transfer_lines
  ].freeze

  belongs_to :company
  # Where this branch's drawers are banked when a shift closes. Set by an admin,
  # not chosen at the till — see #deposit_treasury_or_default.
  belongs_to :deposit_treasury, class_name: "Treasury", optional: true
  # A drawer's over/short at close (see Accounting::DrawerVarianceDocuments).
  # Overage: an Income in this category, into this treasury — the drawer's own
  # deposit safe when blank. Shortage waived by a manager: an Expense in this
  # category. Both categories are created on first use when blank, so closing a
  # drawer never waits on a setting.
  belongs_to :cash_over_treasury, class_name: "Treasury", optional: true
  belongs_to :cash_over_income_category, class_name: "IncomeCategory", optional: true
  belongs_to :cash_short_expense_category, class_name: "ExpenseCategory", optional: true
  # Declared before the associations so it answers first, with one clear message,
  # before any dependent: :destroy below has run.
  before_destroy :refuse_when_it_has_history
  has_many :ingredient_locations, dependent: :destroy
  has_many :ingredients, through: :ingredient_locations
  has_many :location_menu_items, dependent: :destroy
  has_many :menu_items, through: :location_menu_items
  has_many :menu_promos, dependent: :nullify
  has_many :cheapest_free_offers, dependent: :restrict_with_error
  has_many :stock_batches, dependent: :restrict_with_error
  has_many :stock_adjustments, dependent: :restrict_with_error
  has_many :stock_takes, dependent: :restrict_with_error
  has_many :manufacturing_runs, dependent: :restrict_with_error
  has_many :orders, dependent: :restrict_with_error
  has_many :vendor_invoices, dependent: :restrict_with_error
  has_many :printers, dependent: :restrict_with_error
  has_many :cash_drawer_sessions, dependent: :restrict_with_error
  has_many :workstations, dependent: :destroy
  has_many :location_operating_days, dependent: :destroy
  has_many :delivery_areas, dependent: :destroy
  has_many :online_payment_methods, dependent: :destroy
  has_many :menu_visits, dependent: :delete_all
  accepts_nested_attributes_for :online_payment_methods
  has_many :outgoing_stock_transfers, class_name: "StockTransfer", foreign_key: :from_location_id, dependent: :restrict_with_error
  has_many :incoming_stock_transfers, class_name: "StockTransfer", foreign_key: :to_location_id, dependent: :restrict_with_error

  has_many :supplied_ingredients, class_name: "Ingredient", foreign_key: :supply_location_id, dependent: :nullify
  has_many :journal_entries, dependent: :restrict_with_error
  has_many :expenses, dependent: :restrict_with_error
  has_many :incomes, dependent: :restrict_with_error
  has_many :vouchers, dependent: :restrict_with_error
  has_many :fixed_assets, dependent: :restrict_with_error
  has_many :customer_invoices, dependent: :restrict_with_error
  has_many :credit_notes, dependent: :restrict_with_error
  has_many :vendor_credit_notes, dependent: :restrict_with_error
  has_many :import_shipments, dependent: :restrict_with_error
  has_many :digital_wallet_day_closes, dependent: :restrict_with_error
  has_many :online_order_requests, dependent: :restrict_with_error
  has_many :storefront_order_requests, dependent: :restrict_with_error
  has_many :upsell_events, dependent: :restrict_with_error
  has_many :leads, dependent: :nullify
  has_many :user_locations, dependent: :destroy
  has_many :ingredient_location_accesses, dependent: :destroy
  has_many :manufacturing_template_locations, dependent: :destroy
  has_many :outgoing_transfer_templates, class_name: "StockTransferTemplate", foreign_key: :default_from_location_id, dependent: :nullify
  has_many :incoming_transfer_templates, class_name: "StockTransferTemplate", foreign_key: :default_to_location_id, dependent: :nullify
  has_many :sourced_transfer_lines, class_name: "StockTransferLine", foreign_key: :source_location_id, dependent: :restrict_with_error

  validates :name, presence: true, uniqueness: { scope: :company_id }
  validates :slug, presence: true, uniqueness: { scope: :company_id },
    format: { with: /\A[a-z0-9\-]+\z/ }
  validates :location_type, presence: true, inclusion: { in: TYPES }
  validates :pickup_customer_mode, :table_customer_mode, inclusion: { in: CUSTOMER_MODES }
  validates :business_day_start_hour,
            numericality: { only_integer: true, in: 0..23, allow_nil: true }
  validates :table_count, numericality: { only_integer: true, in: 1..200, allow_nil: true }
  validates :table_count, presence: true, if: :table_service?
  validates :business_day_mode, inclusion: { in: BusinessDay::MODES }
  validates :online_accept_timeout_minutes, numericality: { only_integer: true, in: 1..120 }
  validates :online_max_order_cents, numericality: { only_integer: true, greater_than: 0, allow_nil: true }
  validates :cash_variance_alert_cents, numericality: { only_integer: true, greater_than_or_equal_to: 0 }
  validates :food_cost_target_pct, numericality: { greater_than: 0, less_than: 100 }
  validate :online_hours_both_or_neither
  validate :at_least_one_online_payment_method
  validate :edit_orders_pin_is_six_digits
  validate :void_orders_pin_is_six_digits
  validate :discount_pin_is_six_digits
  validate :top_seller_pins_within_row

  before_validation :generate_slug, if: -> { slug.blank? && name.present? }
  before_validation :normalize_business_day_start_hour
  before_validation :normalize_business_day_mode
  before_validation :normalize_online_ordering
  before_validation :normalize_top_seller_pins
  # A blank field would set the NOT NULL column to nil: fall back to the default.
  before_validation { self.cash_variance_alert_cents ||= DEFAULT_CASH_VARIANCE_ALERT_CENTS }
  before_validation { self.food_cost_target_pct ||= DEFAULT_FOOD_COST_TARGET_PCT }

  scope :active, -> { where(active: true) }
  scope :ordered, -> { order(:position, :name) }
  scope :branches, -> { where(location_type: "branch") }
  scope :central_kitchens, -> { where(location_type: "central_kitchen") }
  scope :public_menu_enabled, -> { where(public_menu_enabled: true) }
  scope :publicly_accessible, -> { active.branches.public_menu_enabled }
  scope :default_production, -> { where(default_production_location: true) }
  scope :default_sales, -> { where(default_sales_location: true) }

  before_validation :clear_public_menu_for_non_branches
  before_validation :clear_business_day_settings_for_non_branches
  before_validation :clear_default_production_for_non_central_kitchens
  before_save :unset_other_default_production_locations, if: -> { default_production_location? && active? }
  before_save :unset_other_default_sales_locations, if: -> { default_sales_location? && active? }

  money_input :online_max_order_cents
  money_input :cash_variance_alert_cents

  # Opening hours are wall-clock times ("09:00"), not instants: kept out of
  # time-zone conversion so they read back the same whatever Time.zone is.
  self.skip_time_zone_conversion_for_attributes = %i[online_open_time online_close_time]

  def self.ransackable_attributes(_auth_object = nil)
    %w[name location_type active]
  end

  # One PIN per branch unlocks a placed order for changes at the register. Shared by
  # whoever runs the floor, so it is checked against the branch, not a person; the
  # audit log records which signed-in user typed it.
  EDIT_ORDERS_PIN_MAX_ATTEMPTS = 5
  EDIT_ORDERS_PIN_LOCKOUT = 5.minutes

  # Write-only: the form field always comes back empty.
  attr_reader :edit_orders_pin

  def edit_orders_pin=(raw)
    return if raw.blank?

    @edit_orders_pin_raw = raw
    self.edit_orders_pin_digest = BCrypt::Password.create(raw.to_s)
  end

  def edit_orders_pin_configured?
    edit_orders_pin_digest.present?
  end

  def edit_orders_pin_locked?
    branch_pin_locked?(:edit_orders)
  end

  # Counts failures like the payroll PIN: the fifth wrong one locks the PIN for a
  # few minutes, during which every PIN is refused without being checked.
  def verify_edit_orders_pin(raw)
    verify_branch_pin(:edit_orders, raw)
  end

  # A second branch PIN, six digits, typed at the register to void an order. Same
  # lockout rules as the edit-orders PIN, counted separately.
  attr_reader :void_orders_pin

  def void_orders_pin=(raw)
    return if raw.blank?

    @void_orders_pin_raw = raw
    self.void_orders_pin_digest = BCrypt::Password.create(raw.to_s)
  end

  def void_orders_pin_configured?
    void_orders_pin_digest.present?
  end

  def void_orders_pin_locked?
    branch_pin_locked?(:void_orders)
  end

  def verify_void_orders_pin(raw)
    verify_branch_pin(:void_orders, raw)
  end

  # A third branch PIN, six digits: lets a cashier give a POS discount above the
  # company's limit (Setting.pos_discount_max_percent). Same lockout rules,
  # counted separately.
  attr_reader :discount_pin

  def discount_pin=(raw)
    return if raw.blank?

    @discount_pin_raw = raw
    self.discount_pin_digest = BCrypt::Password.create(raw.to_s)
  end

  def discount_pin_configured?
    discount_pin_digest.present?
  end

  def discount_pin_locked?
    branch_pin_locked?(:discount)
  end

  def verify_discount_pin(raw)
    verify_branch_pin(:discount, raw)
  end

  # The central kitchen production forms should default to. Falls back to the
  # first active central kitchen (by display order) when none is flagged.
  def self.default_production_location
    active.central_kitchens.default_production.ordered.first || active.central_kitchens.ordered.first
  end

  # The location customer invoices preselect. Falls back to the first active
  # branch, then any active location, when none is flagged.
  def self.default_sales_location
    active.default_sales.ordered.first || active.branches.ordered.first || active.ordered.first
  end

  # "off" for delivery and anything else outside CUSTOMER_MODE_ORDER_TYPES.
  def customer_mode_for(order_type)
    return "off" unless CUSTOMER_MODE_ORDER_TYPES.include?(order_type)

    public_send(:"#{order_type}_customer_mode")
  end

  def central_kitchen?
    location_type == "central_kitchen"
  end

  def branch?
    location_type == "branch"
  end

  def effective_business_day_start_hour
    BusinessDay.start_hour(location: self)
  end

  def business_day_start_hour_overridden?
    business_day_start_hour.present?
  end

  def manual_business_day?
    BusinessDay.manual?(location: self)
  end

  def automatic_business_day?
    BusinessDay.automatic?(location: self)
  end

  def ingredient_stock(ingredient)
    ingredient_locations.find_by(ingredient: ingredient)
  end

  def phone_url
    sanitized = phone.to_s.gsub(/[^\d+]/, "")
    return if sanitized.blank?

    "tel:#{sanitized}"
  end

  def whatsapp_url
    digits = whatsapp_number.to_s.gsub(/\D/, "")
    return if digits.blank?

    "https://wa.me/#{digits}"
  end

  # The branch's own treasury when an admin has named one, otherwise the company
  # default so the cash still lands somewhere traceable. Callers should warn when
  # they end up on the fallback — see #deposit_treasury_configured?.
  def deposit_treasury_or_default
    deposit_treasury || Treasury.default_treasury
  end

  # The categories a drawer's over/short is booked to. Created on first use and
  # remembered on the branch, so a cashier closing at midnight is never stopped
  # by a setting nobody filled in. One shared category per company by name, so
  # several branches don't each grow their own copy.
  def cash_over_income_category!
    cash_over_income_category || remember!(:cash_over_income_category,
      IncomeCategory.find_or_create_by!(company: company,
                                        name: I18n.t("accounting.cash_drawer.variance_docs.over_category", locale: I18n.default_locale)) do |c|
        c.category_type = "other"
      end)
  end

  def cash_short_expense_category!
    cash_short_expense_category || remember!(:cash_short_expense_category,
      ExpenseCategory.find_or_create_by!(company: company,
                                         name: I18n.t("accounting.cash_drawer.variance_docs.short_category", locale: I18n.default_locale)) do |c|
        c.category_type = "other"
      end)
  end

  def deposit_treasury_configured?
    deposit_treasury_id.present?
  end

  # Whether a customer can place a self-order on the public menu right now: the
  # branch has online ordering on, its public menu is reachable, and `now` falls
  # inside the online hours in the company's timezone. No hours set = any time.
  # A window whose close is earlier than its open runs past midnight
  # (18:00–02:00 is open at 23:00 and at 01:00).
  # Call-center staff may send orders here (OnlineOrders::SubmitService staff:).
  # Separate from the public-menu switch and hours: the branch decides on each
  # request anyway, and a closed public menu shouldn't stop the phone room.
  def taking_call_center_orders?
    call_center_enabled? && active? && branch?
  end

  # The public menu is open to visitors; the same rule as the scope above.
  def publicly_accessible?
    public_menu_enabled? && active? && branch?
  end

  def accepting_online_orders?(now = Time.current)
    return false unless online_ordering_enabled? && active? && branch? && public_menu_enabled?
    return true if online_open_time.nil? || online_close_time.nil?

    within_online_hours?(now)
  end

  def online_hours_set?
    online_open_time.present? && online_close_time.present?
  end

  # One row per method the public checkout can offer (OnlinePaymentMethod::METHODS),
  # saved or not, for the settings form. A branch that never saved any offers cash
  # only, which is how self-ordering worked before methods were configurable.
  def online_payment_options
    saved = online_payment_methods.index_by(&:payment_method)
    OnlinePaymentMethod::METHODS.map do |method|
      saved[method] || online_payment_methods.build(payment_method: method, enabled: method == "cash")
    end
  end

  # What the customer can choose at checkout, in METHODS order.
  def offered_online_payment_methods
    saved = online_payment_methods.to_a
    return [OnlinePaymentMethod.new(location: self, payment_method: "cash", enabled: true)] if saved.empty?

    saved.select(&:enabled?).sort_by { |m| OnlinePaymentMethod::METHODS.index(m.payment_method) }
  end

  # online_max_order_cents is not a ceiling: above it (food plus delivery fee) a
  # public order must be paid first, so only the "pay before ordering" methods
  # are offered. The amount itself still allows every method.
  def online_prepay_required?(total_cents)
    online_max_order_cents.present? && total_cents.to_i > online_max_order_cents
  end

  # The methods a public checkout of this total may use.
  def online_payment_methods_for(total_cents)
    methods = offered_online_payment_methods
    online_prepay_required?(total_cents) ? methods.select(&:requires_proof?) : methods
  end

  # Where the "Most sold" row shows: the register (:pos) and/or the online menu
  # (:public), which the call center also orders from.
  def top_sellers_on?(channel)
    channel.to_sym == :pos ? pos_top_sellers_enabled? : online_top_sellers_enabled?
  end

  def history?
    HISTORY_ASSOCIATIONS.any? { |name| public_send(name).exists? } ||
      ingredient_locations.where.not(quantity_on_hand: 0).exists?
  end

  private

  def refuse_when_it_has_history
    return unless history?

    errors.add(:base, I18n.t("admin.locations.delete_blocked", name: name))
    throw :abort
  end

  # The form sends one hidden blank so an emptied list still saves; drop it and
  # any repeat, keeping the order the manager set.
  def normalize_top_seller_pins
    self.top_seller_pinned_item_ids = Array(top_seller_pinned_item_ids).compact_blank.uniq
  end

  def top_seller_pins_within_row
    return if top_seller_pinned_item_ids.size <= TOP_SELLERS_ROW_SIZE

    errors.add(:base, I18n.t("admin.locations.top_sellers.too_many_pins", count: TOP_SELLERS_ROW_SIZE))
  end

  def edit_orders_pin_is_six_digits
    return if @edit_orders_pin_raw.blank?

    errors.add(:edit_orders_pin, :invalid) unless @edit_orders_pin_raw.to_s.match?(/\A\d{6}\z/)
  end

  def void_orders_pin_is_six_digits
    return if @void_orders_pin_raw.blank?

    errors.add(:void_orders_pin, :invalid) unless @void_orders_pin_raw.to_s.match?(/\A\d{6}\z/)
  end

  def discount_pin_is_six_digits
    return if @discount_pin_raw.blank?

    errors.add(:discount_pin, :invalid) unless @discount_pin_raw.to_s.match?(/\A\d{6}\z/)
  end

  # `kind` is :edit_orders, :void_orders or :discount: the prefix of that PIN's three columns.
  def branch_pin_locked?(kind)
    locked_until = self["#{kind}_pin_locked_until"]
    locked_until.present? && locked_until.future?
  end

  def verify_branch_pin(kind, raw)
    digest = self["#{kind}_pin_digest"]
    return false if digest.blank?
    return false if branch_pin_locked?(kind)

    attempts_column = "#{kind}_pin_failed_attempts"
    locked_column = "#{kind}_pin_locked_until"
    if branch_pin_matches?(digest, raw)
      update_columns(attempts_column => 0, locked_column => nil) if self[attempts_column].positive?
      return true
    end

    attempts = self[attempts_column] + 1
    if attempts >= EDIT_ORDERS_PIN_MAX_ATTEMPTS
      update_columns(attempts_column => 0, locked_column => EDIT_ORDERS_PIN_LOCKOUT.from_now)
    else
      update_columns(attempts_column => attempts)
    end
    false
  end

  def branch_pin_matches?(digest, raw)
    BCrypt::Password.new(digest) == raw.to_s
  rescue BCrypt::Errors::InvalidHash
    false
  end

  def clear_public_menu_for_non_branches
    self.public_menu_enabled = false unless branch?
  end

  def clear_business_day_settings_for_non_branches
    return if branch?

    self.business_day_start_hour = nil
    self.business_day_mode = BusinessDay::DEFAULT_MODE
  end

  def clear_default_production_for_non_central_kitchens
    self.default_production_location = false unless central_kitchen?
  end

  def unset_other_default_production_locations
    Location.where(default_production_location: true)
      .where.not(id: id)
      .update_all(default_production_location: false)
  end

  def unset_other_default_sales_locations
    Location.where(default_sales_location: true)
      .where.not(id: id)
      .update_all(default_sales_location: false)
  end

  def normalize_business_day_start_hour
    self.business_day_start_hour = nil if business_day_start_hour.blank?
  end

  def within_online_hours?(now)
    zone = Time.find_zone(company&.timezone.presence || Time.zone.name) || Time.zone
    local = now.in_time_zone(zone)
    current = local.hour * 3600 + local.min * 60 + local.sec
    open = seconds_of_day(online_open_time)
    close = seconds_of_day(online_close_time)

    if open == close
      true # same open and close: round the clock
    elsif open < close
      current >= open && current < close
    else
      current >= open || current < close
    end
  end

  def seconds_of_day(time)
    time.hour * 3600 + time.min * 60 + time.sec
  end

  def normalize_online_ordering
    self.online_ordering_enabled = false unless branch?
    self.online_accept_timeout_minutes = 10 if online_accept_timeout_minutes.blank?
  end

  # Turning every method off would leave customers a checkout they can never send.
  def at_least_one_online_payment_method
    rows = online_payment_methods.reject(&:marked_for_destruction?)
    return if rows.empty? || rows.any?(&:enabled?)

    errors.add(:base, I18n.t("admin.locations.online_ordering.errors.no_payment_method"))
  end

  def online_hours_both_or_neither
    return if online_open_time.present? == online_close_time.present?

    errors.add(:base, I18n.t("admin.locations.online_ordering.errors.hours_both_or_neither"))
  end

  def normalize_business_day_mode
    self.business_day_mode = BusinessDay::DEFAULT_MODE if business_day_mode.blank?
  end

  def generate_slug
    base = name.to_s.parameterize.presence || "location"
    candidate = base
    counter = 1
    scope = Location.unscoped.where(company_id: company_id).where.not(id: id)
    while scope.exists?(slug: candidate)
      candidate = "#{base}-#{counter}"
      counter += 1
    end
    self.slug = candidate
  end

  def assign_company
    self.company ||= Current.company
  end

  def remember!(association, record)
    update_column(:"#{association}_id", record.id)
    association(association).target = record
    record
  end
end
