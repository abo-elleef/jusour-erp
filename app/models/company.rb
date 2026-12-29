# frozen_string_literal: true

class Company < ApplicationRecord
  # Industry profiles. The profile drives which modules are on by default.
  BUSINESS_TYPES = %w[restaurant distribution].freeze

  # Toggleable modules. A feature is ON unless the company's profile turns it off
  # (see PROFILE_FEATURE_DEFAULTS) or a per-company override says otherwise.
  # `menu` covers menu-based selling as a whole — the menu catalogue, the POS
  # tickets it produces, and the reports built on them (sales, food cost, usage,
  # tax). A distributor sells products from a price list, not dishes from a menu,
  # so all of it is off for them.
  # `storefront` is the public product-catalog website (see Storefront) — a
  # distributor's answer to the restaurant's per-branch public menu.
  # `variants` groups products sold in several versions (shades, sizes) into
  # product families — see ProductFamily.
  FEATURES = %w[manufacturing attendance kds menu ar_credit_sales price_tiers landed_cost leads storefront variants].freeze

  # Per-profile default state. Anything not listed defaults to ON.
  PROFILE_FEATURE_DEFAULTS = {
    "restaurant"   => { "ar_credit_sales" => false, "price_tiers" => false, "landed_cost" => false, "leads" => false,
                        "storefront" => false, "variants" => false },
    "distribution" => { "manufacturing" => false, "attendance" => false, "kds" => false, "menu" => false }
  }.freeze

  has_many :users, dependent: :destroy
  has_many :locations, dependent: :destroy
  has_many :orders, dependent: :destroy
  has_many :units, dependent: :destroy
  has_many :attendance_statuses, dependent: :destroy
  has_many :staff_attendances, dependent: :destroy
  has_many :cash_drawer_sessions, dependent: :destroy
  has_many :customers, dependent: :destroy
  has_many :leads, dependent: :destroy
  has_one :storefront, dependent: :destroy
  has_one :company_setting

  # Step 6 of the running average plan: once switched on, ingredient cost
  # follows Inventory::RunningAverageCost instead of being typed.
  def ingredient_cost_from_average?
    company_setting&.ingredient_cost_from_average? || false
  end
  has_associated_audits

  validates :name, presence: true
  validates :slug, presence: true, uniqueness: true, format: { with: /\A[a-z0-9\-]+\z/ }
  validates :timezone, :currency, :locale, presence: true
  validates :business_type, inclusion: { in: BUSINESS_TYPES }

  # The restaurant's own domain for its public menu (see MenuDomain).
  before_validation :normalize_menu_domain
  validates :menu_domain, format: { with: Storefront::CUSTOM_DOMAIN_FORMAT }, uniqueness: { case_sensitive: false },
    allow_nil: true
  validate :menu_domain_is_free, if: :menu_domain_changed?

  # The code from Google Search Console's HTML tag, shown on the client's own
  # website or menu domain (SearchListingHelper#google_verification_tag).
  before_validation :normalize_google_site_verification
  validates :google_site_verification, format: { with: /\A[A-Za-z0-9_-]{20,100}\z/ }, allow_nil: true

  after_create :seed_default_units
  after_create :seed_default_attendance_statuses
  after_create :seed_default_roles
  after_create :seed_default_ticket_categories

  # Subscription. `paid_until` NULL = no expiry (internal / demo / legacy).
  # After the date passes the company keeps working for a grace period, with
  # the owner nagged by a banner; after that sign-in is locked until renewed.
  SUBSCRIPTION_GRACE_DAYS = 7
  SUBSCRIPTION_WARNING_DAYS = 7

  # :suspended (switched off by us), :expired (past grace), :grace (past the
  # date, still working), :expiring (date within the warning window), :ok.
  def subscription_status(today = subscription_today)
    return :suspended unless active?
    return :ok if paid_until.nil?

    if today > paid_until + SUBSCRIPTION_GRACE_DAYS
      :expired
    elsif today > paid_until
      :grace
    elsif today >= paid_until - SUBSCRIPTION_WARNING_DAYS
      :expiring
    else
      :ok
    end
  end

  def access_blocked?
    %i[suspended expired].include?(subscription_status)
  end

  # Whole days until paid_until (negative once passed); nil when there is no expiry.
  def days_until_expiry(today = subscription_today)
    paid_until && (paid_until - today).to_i
  end

  # Last day of work before the lock, for the "grace" banner.
  def grace_ends_on
    paid_until && paid_until + SUBSCRIPTION_GRACE_DAYS
  end

  # Record a payment: extend from the later of today and the current expiry, so
  # renewing early never loses the days already paid for.
  def extend_subscription!(months:)
    base = [paid_until, subscription_today].compact.max
    update!(paid_until: base >> months)
  end

  # Names of units this company can use (built-in + custom, active only).
  def unit_names
    units.active.pluck(:name)
  end

  def restaurant?
    business_type == "restaurant"
  end

  def distribution?
    business_type == "distribution"
  end

  # Transfer lines carry an order limit and a counted balance so a branch can
  # work out what to ask the kitchen for (requested = limit - counted). That is
  # a restaurant restocking habit; a distributor just types the quantity.
  def stock_transfer_count_columns?
    !distribution?
  end

  # The name printed on a receipt. The branch's own name when the slip belongs
  # to a branch, otherwise this company's name — never the product's.
  def receipt_name(location: nil)
    location&.name.presence || name
  end

  # A branch's menu on the restaurant's own domain; nil before one is connected.
  def menu_domain_url(location = nil)
    return if menu_domain.blank?

    ["https://#{menu_domain}", location&.slug].compact.join("/")
  end

  # Is a toggleable module on for this company? A per-company override wins;
  # otherwise the industry profile's default applies (ON unless it opts out).
  def feature_enabled?(feature)
    key = feature.to_s
    overrides = feature_overrides || {}
    return overrides[key] == true if overrides.key?(key)

    PROFILE_FEATURE_DEFAULTS.dig(business_type, key) != false
  end

  # Payroll day base: the daily rate is the monthly salary divided by this
  # (company setting, 30 when never set). See Accounting::AttendanceMonthService
  # for how a base other than 30 changes the pay rule.
  def payroll_days_base
    days = company_setting&.payroll_days_base.to_i
    days.between?(1, 31) ? days : User::WORK_DAYS_PER_MONTH
  end

  # Most O (planned off) days one staff member may have in a month on the
  # attendance grid. 0 = no limit.
  def max_off_days_per_month
    [company_setting&.max_off_days_per_month.to_i, 0].max
  end

  def self.ransackable_attributes(_auth_object = nil)
    %w[name slug active created_at]
  end

  private

  def normalize_menu_domain
    self.menu_domain = Storefront.normalize_domain(menu_domain)
  end

  # Google gives a whole <meta> tag to copy; only its code is kept.
  def normalize_google_site_verification
    pasted = google_site_verification.to_s.strip
    code = pasted.start_with?("<") ? pasted[/\bcontent\s*=\s*["']([^"']*)["']/i, 1] || pasted : pasted
    self.google_site_verification = code.strip.presence
  end

  # Not one of the platform's hosts, and not already a storefront's website.
  def menu_domain_is_free
    return if menu_domain.blank?

    if Storefront.platform_host?(menu_domain)
      errors.add(:menu_domain, :exclusion)
    elsif Storefront.unscoped_by_company.exists?(["lower(custom_domain) = ?", menu_domain])
      errors.add(:menu_domain, :taken)
    end
  end

  def subscription_today
    Time.find_zone(timezone)&.today || Date.current
  end

  def seed_default_units
    Unit.seed_defaults!(self)
  end

  def seed_default_attendance_statuses
    AttendanceStatus.seed_defaults!(self)
  end

  def seed_default_roles
    Roles::Seeder.call(self)
  end

  def seed_default_ticket_categories
    TicketCategory.seed_defaults!(self)
  end
end
