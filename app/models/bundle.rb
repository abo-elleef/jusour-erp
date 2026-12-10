# frozen_string_literal: true

# A fixed-price set of products sold only whole (distribution vertical — the
# Bazzar "bundle"). It is not the restaurant Combo: a combo is made of menu
# items and sold on POS orders, a bundle is made of products and sold on
# customer invoices (and the storefront).
#
# On an invoice it becomes a CustomerInvoiceBundle plus normal product lines
# (see Sales::BundleLines), so stock, COGS and the sales reports are unchanged.
class Bundle < ApplicationRecord
  include Tenantable
  include MoneyInputs

  audited associated_with: :company, except: %i[company_id]
  # BundleItem changes.
  has_associated_audits

  money_input :price_cents
  monetize :price_cents

  has_many :bundle_items, -> { order(:position, :created_at) }, dependent: :destroy, inverse_of: :bundle
  has_many :ingredients, through: :bundle_items
  # Sold at least once: kept for the invoices' sake. Deactivate it instead.
  has_many :customer_invoice_bundles, dependent: :restrict_with_error

  # Storefront photos, same sizes as a product listing's.
  has_many_attached :images do |attachable|
    StorefrontListing::IMAGE_VARIANTS.each do |name, transform|
      attachable.variant name, **transform, format: :jpeg, preprocessed: true
    end
  end

  accepts_nested_attributes_for :bundle_items, allow_destroy: true,
    reject_if: proc { |attrs| attrs["ingredient_id"].blank? && attrs["target"].blank? && attrs["product_family_id"].blank? }

  validates :name, presence: true, uniqueness: { scope: :company_id, case_sensitive: false }, length: { maximum: 120 }
  validates :name_ar, length: { maximum: 120 }
  validates :price_cents, presence: true, numericality: { greater_than_or_equal_to: 0 }
  validate :at_least_one_unit
  validate :no_repeated_products
  validate :ends_on_after_starts_on
  validates :slug, uniqueness: { scope: :company_id, case_sensitive: false }, allow_nil: true,
    format: { with: StorefrontListing::SLUG_FORMAT }
  validates :description_ar, length: { maximum: 3_000 }
  validate :images_are_acceptable

  # A published bundle gets a web address from its name the first time.
  before_validation :generate_slug, if: -> { storefront_published? && slug.blank? && name.present? }

  normalizes :name, :name_ar, with: ->(value) { value.to_s.strip }

  scope :active, -> { where(active: true) }
  scope :ordered, -> { order(:name) }
  # Sellable on a given day: active and inside its dates (either may be blank).
  scope :available_on, lambda { |date = Date.current|
    active.where("(bundles.starts_on IS NULL OR bundles.starts_on <= :d) AND (bundles.ends_on IS NULL OR bundles.ends_on >= :d)", d: date)
  }

  # What the public website shows and sells: published, sellable today, priced.
  scope :storefront_visible, -> { available_on(Date.current).where(storefront_published: true).where("bundles.price_cents > 0") }

  def self.ransackable_attributes(_auth_object = nil)
    %w[name name_ar price_cents active starts_on ends_on]
  end

  def self.ransackable_associations(_auth_object = nil)
    []
  end

  def display_name(locale: I18n.locale)
    return name_ar.presence || name if locale.to_s == "ar"

    name
  end

  def display_description(locale: I18n.locale)
    return description_ar.presence || description if locale.to_s == "ar"

    description.presence || description_ar
  end

  # The website's basket keys bundles apart from products by this prefix
  # (see StorefrontOrders::QuoteService).
  BASKET_PREFIX = "bundle:"

  # The storefront basket key: "bundle:<id>", and for "any version" items the
  # versions picked per bundle, "|<ingredient_id>*<units>" each, sorted so the
  # same picks always give the same key.
  def self.basket_key_with_picks(bundle_id, picks)
    parts = picks.to_h.select { |_, units| units.to_i.positive? }.sort.map { |id, units| "#{id}*#{units.to_i}" }
    ([ "#{BASKET_PREFIX}#{bundle_id}" ] + parts).join("|")
  end

  # [bundle_id, { ingredient_id => units }] from a basket key, or nil.
  def self.parse_basket_key(key)
    head, *parts = key.to_s.delete_prefix(BASKET_PREFIX).split("|")
    picks = {}
    parts.each do |part|
      id, units = part.split("*", 2)
      return nil unless units.to_s.match?(/\A\d{1,4}\z/) && units.to_i.positive? && id.present? && !picks.key?(id)

      picks[id] = units.to_i
    end
    [head, picks]
  end

  def basket_key
    "#{BASKET_PREFIX}#{id}"
  end

  def storefront_visible?
    storefront_published? && available_on? && price_cents.to_i.positive?
  end

  def ordered_images
    images.attachments.sort_by { |attachment| [attachment.created_at || Time.current, attachment.id.to_s] }
  end

  def cover_image
    ordered_images.first
  end

  def available_on?(date = Date.current)
    active? && (starts_on.nil? || starts_on <= date) && (ends_on.nil? || ends_on >= date)
  end

  # "scheduled" = active but not yet started; "expired" = active, end passed.
  def availability(date = Date.current)
    return "inactive" unless active?
    return "scheduled" if starts_on && starts_on > date
    return "expired" if ends_on && ends_on < date

    "available"
  end

  # What the products would cost one by one at their selling prices.
  def list_price_cents
    live_items.sum { |item| item.unit_list_price_cents * item.quantity.to_i }
  end

  # Items sold as "any version of a family", whose versions are picked per sale.
  def family_items
    live_items.select(&:family_item?)
  end

  def saving_cents
    list_price_cents - price_cents.to_i
  end

  def used?
    customer_invoice_bundles.exists?
  end

  def live_items
    bundle_items.reject(&:marked_for_destruction?)
  end

  private

  # At least one piece. A single product at its own price is allowed on
  # purpose: that is how the distribution vertical runs an offer (like a
  # restaurant promo), with the bundle's dates as the offer period.
  def at_least_one_unit
    return if live_items.sum { |item| item.quantity.to_i } >= 1

    errors.add(:bundle_items, :too_few)
  end

  # Each product or family once; and not a product next to "any version" of
  # its own family, which would make the picked versions ambiguous.
  def no_repeated_products
    ids = live_items.map(&:ingredient_id).compact
    family_ids = live_items.map(&:product_family_id).compact
    if ids.size != ids.uniq.size || family_ids.size != family_ids.uniq.size
      return errors.add(:bundle_items, :repeated_product)
    end
    return if family_ids.empty? || ids.empty?

    return unless Ingredient.where(id: ids, product_family_id: family_ids).exists?

    errors.add(:bundle_items, :product_and_its_family)
  end

  def generate_slug
    base = StorefrontListing.slugify(name).presence || "bundle"
    candidate = base
    n = 2
    siblings = self.class.unscoped_by_company.where(company_id: company_id || Current.company&.id).where.not(id: id)
    while siblings.exists?(slug: candidate)
      candidate = "#{base}-#{n}"
      n += 1
    end
    self.slug = candidate
  end

  def images_are_acceptable
    return unless attachment_changes["images"]

    errors.add(:images, :too_many, count: StorefrontListing::MAX_IMAGES) if images.size > StorefrontListing::MAX_IMAGES
    images.each do |image|
      errors.add(:images, :invalid_image_type) unless Storefront::IMAGE_CONTENT_TYPES.include?(image.blob.content_type)
      errors.add(:images, :image_too_large) if image.blob.byte_size > Storefront::MAX_IMAGE_SIZE
    end
  end

  def ends_on_after_starts_on
    return if starts_on.blank? || ends_on.blank? || ends_on >= starts_on

    errors.add(:ends_on, :must_be_after_starts)
  end
end
