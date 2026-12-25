# frozen_string_literal: true

# A zone a branch delivers self-orders to, with its own delivery fee. The
# customer picks one at checkout; the fee in force then is copied onto the order,
# so editing or removing an area later never changes past orders.
class DeliveryArea < ApplicationRecord
  include Tenantable
  include MoneyInputs

  INDEX_SORTABLE_COLUMNS = %w[position name fee_cents delivery_minutes active created_at].freeze
  INDEX_DEFAULT_SORT = "position"
  # A register page opened before an offer ended still shows its price.
  DISCOUNT_GRACE = 30.minutes
  DISCOUNT_TYPES = %w[percentage fixed_amount].freeze

  belongs_to :location
  # The courier that serves this area — needed by storefront (distribution)
  # orders, whose delivery invoices must name a shipping company.
  belongs_to :shipping_company, optional: true

  # A blank fee field means "free delivery", not "no fee recorded": the column is
  # NOT NULL, and money_input turns a blank *_pounds into nil.
  before_validation { self.fee_cents ||= 0 }
  before_validation { self.position ||= 0 }
  before_validation :clear_discount_without_type

  validates :name, presence: true, uniqueness: { scope: :location_id, case_sensitive: false }
  validates :fee_cents, numericality: { only_integer: true, greater_than_or_equal_to: 0 }
  # Minutes on the road from the branch; blank = customers see no expected time.
  validates :delivery_minutes, numericality: { only_integer: true, in: 0..600, allow_nil: true, message: ->(*) { I18n.t("admin.prep_time.errors.minutes", min: 0, max: 600) } }
  validates :position, numericality: { only_integer: true }
  validate :location_is_a_branch
  validates :discount_type, inclusion: { in: DISCOUNT_TYPES }, allow_nil: true
  validate :discount_value_fits_type
  validate :discount_ends_after_it_starts

  money_input :fee_cents

  scope :active, -> { where(active: true) }
  scope :ordered, -> { order(:position, :name) }

  def display_name(locale = I18n.locale)
    locale.to_s == "ar" && name_ar.present? ? name_ar : name
  end

  def discount?
    discount_type.present?
  end

  # :running, :scheduled or :ended; nil without an offer.
  def discount_status(at = Time.current)
    return unless discount?
    return :running if discount_active?(at)

    discount_starts_at.present? && discount_starts_at > at ? :scheduled : :ended
  end

  def discount_active?(at = Time.current)
    discount? && (discount_starts_at.nil? || discount_starts_at <= at) &&
      (discount_ends_at.nil? || discount_ends_at >= at)
  end

  # What the customer pays for delivery right now. fee_cents stays the standard
  # fee; the restaurant or distributor covers the difference, not the driver.
  def charged_fee_cents(at = Time.current)
    discount_active?(at) ? discounted_fee_cents : fee_cents
  end

  # What the offer takes off the standard fee right now.
  def fee_discount_cents(at = Time.current)
    fee_cents - charged_fee_cents(at)
  end

  # The two fee arguments of a quote; no area (pickup) costs nothing.
  def self.fee_quote(area, at: Time.current)
    { delivery_fee_cents: area ? area.charged_fee_cents(at) : 0,
      delivery_fee_discount_cents: area ? area.fee_discount_cents(at) : 0 }
  end

  # The discount a fee entered at the register stands for: the offer's, when it is
  # the offer's price; none for any other amount.
  def discount_behind(cents, at = Time.current)
    return 0 unless discount_active?(at) || discount_active?(at - DISCOUNT_GRACE)

    cents == discounted_fee_cents ? fee_cents - cents : 0
  end

  # The fee under the offer, running or not. A percentage lands on a whole pound
  # (delivery is mostly paid in cash), but never above the standard fee; an
  # amount bigger than the fee makes delivery free.
  def discounted_fee_cents
    case discount_type
    when "percentage"
      pounds = (fee_cents * (100 - discount_value) / 10_000).round
      [pounds * 100, fee_cents].min
    when "fixed_amount" then [fee_cents - (discount_value * 100).round, 0].max
    else fee_cents
    end
  end

  private

  # No type means no offer, so nothing half-set is left behind.
  def clear_discount_without_type
    self.discount_type = discount_type.presence
    return if discount_type

    self.discount_value = self.discount_starts_at = self.discount_ends_at = nil
  end

  def discount_value_fits_type
    return unless discount?

    raw = discount_value_before_type_cast.to_s.strip
    value = BigDecimal(raw, exception: false)
    valid = value&.finite? && value.positive? && value <= (discount_type == "percentage" ? 100 : 1_000_000)
    return if valid && discount_value.positive?

    errors.add(:base, I18n.t("admin.delivery_areas.errors.discount_#{discount_type == "percentage" ? "percentage" : "amount"}"))
  end

  def discount_ends_after_it_starts
    return if discount_starts_at.nil? || discount_ends_at.nil? || discount_ends_at > discount_starts_at

    errors.add(:base, I18n.t("admin.delivery_areas.errors.discount_period"))
  end

  # Restaurant delivery runs from branches; a distribution warehouse that
  # takes website orders delivers too.
  def location_is_a_branch
    return if location.nil? || location.branch? || location.storefront_orders_enabled?

    errors.add(:location, I18n.t("admin.delivery_areas.errors.must_be_branch"))
  end
end
