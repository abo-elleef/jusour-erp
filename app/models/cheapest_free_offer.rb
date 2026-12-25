# frozen_string_literal: true

# "Take 3 sandwiches, the cheapest is free", or "take 2, half off the cheapest".
# Counts the pieces on an order from the offer's categories; every full set
# (set_size, the marked-down piece included) takes discount_percent off one piece,
# always the cheapest ones; 100 makes them free. The arithmetic is in
# Promos::CheapestFree, and the discount rows are kept by Promos::SyncCheapestFree.
class CheapestFreeOffer < ApplicationRecord
  include Tenantable

  audited associated_with: :company, except: %i[company_id]

  belongs_to :location, optional: true
  # An offer that gave a discount stays on record: switch it off instead.
  has_many :order_discounts, dependent: :restrict_with_error

  before_validation do
    self.category_ids = Array(category_ids).compact_blank.uniq
    self.excluded_menu_item_ids = Array(excluded_menu_item_ids).compact_blank.uniq
  end

  validates :name, presence: true
  validates :set_size, numericality: { only_integer: true, greater_than_or_equal_to: 2, less_than_or_equal_to: 99 }
  validates :discount_percent, numericality: { only_integer: true, greater_than_or_equal_to: 1, less_than_or_equal_to: 100 }
  validates :starts_at, :ends_at, presence: true
  validate :ends_after_starts
  validate :has_categories
  validate :no_overlapping_offer

  scope :active, -> { where(active: true) }
  scope :active_at, ->(at = Time.current) { active.where("starts_at <= ? AND ends_at >= ?", at, at) }
  scope :for_location, lambda { |location|
    location.blank? ? none : where(location_id: [nil, location.id])
  }
  scope :ordered, -> { order(starts_at: :desc, name: :asc) }

  def active_now?(at = Time.current)
    active? && starts_at <= at && ends_at >= at
  end

  def upcoming?(at = Time.current)
    active? && starts_at > at
  end

  def free?
    discount_percent == 100
  end

  # What comes off one piece of this price, rounded to the piastre. The offline
  # register rounds the same way in utils/cheapest_free.js.
  def discount_cents_for(unit_cents)
    ((unit_cents * discount_percent) + 50) / 100
  end

  # Does this menu item count towards a set?
  def covers?(category_id:, menu_item_id:)
    category_ids.include?(category_id) && !excluded_menu_item_ids.include?(menu_item_id)
  end

  def categories
    Category.where(id: category_ids).ordered
  end

  private

  def ends_after_starts
    return if starts_at.blank? || ends_at.blank? || ends_at > starts_at

    errors.add(:ends_at, :must_be_after_starts)
  end

  def has_categories
    errors.add(:category_ids, :blank) unless categories.exists?
  end

  # One sandwich must never count towards two offers, so two running offers may
  # not share a category at the same branch at the same time.
  def no_overlapping_offer
    return if !active? || starts_at.blank? || ends_at.blank? || category_ids.empty?

    others = self.class.active.where.not(id: id)
                 .where("starts_at <= ? AND ends_at >= ?", ends_at, starts_at)
                 .where("category_ids && ARRAY[?]::uuid[]", category_ids)
    others = others.where(location_id: [nil, location_id]) if location_id.present?
    other = others.first
    errors.add(:category_ids, :in_another_offer, name: other.name) if other
  end
end
