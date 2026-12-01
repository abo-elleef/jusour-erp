# frozen_string_literal: true

class ModifierGroup < ApplicationRecord
  include Tenantable

  # Options list by the admin's sort order; ties go cheapest first, then by
  # name. Same order on the POS, the public menu, the offline register and admin.
  has_many :modifiers, -> { order(:position, :price_adjustment_cents, :name, :id) }, dependent: :destroy
  has_many :menu_item_modifier_groups, dependent: :destroy
  has_many :menu_items, through: :menu_item_modifier_groups

  validates :name, presence: true
  validates :max_selections, numericality: { only_integer: true, greater_than: 0 }, allow_nil: true

  # Customers on the public menu see public_name when it is filled in; staff
  # (POS, kitchen tickets, receipts, reports) always see name.
  before_validation { self.public_name = public_name.to_s.strip.presence }

  # The cap only means something for a multi-select group; a single-choice
  # group is always "pick one".
  before_validation { self.max_selections = nil unless multi_select }

  # A split group spreads an item's pieces across its options (12 pieces:
  # 4 hot + 8 cold) instead of picking one, so it is never multi-select, and
  # each option's recipe is for one piece. How many pieces an item splits is
  # set where the group is attached (MenuItemModifierGroup#split_count).
  before_validation do
    if split
      self.multi_select = false
      self.max_selections = nil
    end
  end

  # The options a cashier or customer may pick. Filters the loaded list, so a
  # `includes(:modifiers)` preload still covers it. Admin screens use `modifiers`.
  def available_modifiers
    modifiers.select(&:active?)
  end

  def display_name_for_public
    public_name.presence || name
  end

  scope :ordered, -> { order(:position, :name) }

  accepts_nested_attributes_for :modifiers, allow_destroy: true,
    reject_if: proc { |attrs| attrs["name"].blank? }

  def self.ransackable_attributes(_auth_object = nil)
    %w[name public_name required multi_select max_selections position split]
  end

  def self.ransackable_associations(_auth_object = nil)
    %w[modifiers menu_items]
  end
end
