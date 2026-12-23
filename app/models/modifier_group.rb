# frozen_string_literal: true

class ModifierGroup < ApplicationRecord
  include Tenantable

  audited associated_with: :company, except: %i[company_id]
  # Its options' changes (Modifier), for the History tab.
  has_associated_audits

  # How the customer picks: one option, several, or the pieces split across them.
  CHOICE_TYPES = %w[single multi split].freeze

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
    reject_if: proc { |attrs| attrs["id"].blank? && attrs["name"].blank? }

  # Several existing items may use the group, so a new way of picking has to
  # work for each of them before it is saved (see #items_can_take_choice_type).
  # split_counts: { menu item id => pieces }, asked for when the group is split.
  attr_reader :split_counts

  def split_counts=(counts)
    @split_counts = counts.to_h.transform_keys(&:to_s)
  end

  validate :items_can_take_choice_type, on: :update
  after_update :save_split_counts, if: :split_counts

  def choice_type
    return "split" if split

    multi_select ? "multi" : "single"
  end

  def choice_type=(type)
    self.split = type == "split"
    self.multi_select = type == "multi"
  end

  # An option that was ordered is kept for the old orders, so its group is too.
  def ordered?
    OrderItemModifier.where(modifier_id: modifiers.select(:id)).exists?
  end

  # Every change to the group, its options and those options' recipes, newest
  # first. Options deleted since are found through their own audits.
  def full_history
    option_ids = Audited::Audit.where(associated_type: "ModifierGroup", associated_id: id, auditable_type: "Modifier").select(:auditable_id)
    own_and_associated_audits
      .or(Audited::Audit.where(associated_type: "Modifier", associated_id: option_ids))
      .or(Audited::Audit.where(associated_type: "Modifier", associated_id: Modifier.where(modifier_group_id: id).select(:id)))
      .includes(:user).reorder(created_at: :desc, version: :desc)
  end

  # Saves the order the groups are dragged into, and gives it to every item:
  # the POS and the public menu read each item's own copy.
  def self.reorder!(ids)
    transaction do
      ids.each_with_index { |id, index| where(id: id).update_all(position: index) }
      sync_item_order!(MenuItemModifierGroup.where(modifier_group_id: ids).distinct.pluck(:menu_item_id))
    end
  end

  # Puts the groups of these items in the groups' own order.
  def self.sync_item_order!(menu_item_ids)
    order = ordered.pluck(:id).each_with_index.to_h
    MenuItemModifierGroup.where(menu_item_id: menu_item_ids).group_by(&:menu_item_id).each_value do |links|
      links.sort_by { |link| order.fetch(link.modifier_group_id, order.size) }.each_with_index do |link, index|
        link.update_columns(position: index) unless link.position == index
      end
    end
  end

  def self.ransackable_attributes(_auth_object = nil)
    %w[name public_name required multi_select max_selections position split]
  end

  def self.ransackable_associations(_auth_object = nil)
    %w[modifiers menu_items]
  end

  private

  # Turning a used group into a split or a multiple choice would leave its items
  # unsellable (no piece count) or their per-choice recipes meaningless.
  def items_can_take_choice_type
    if (split || multi_select) && (will_save_change_to_split? || will_save_change_to_multi_select?)
      names = menu_item_modifier_groups.where(recipe_matrix: true).includes(:menu_item).map { |link| link.menu_item.name }
      errors.add(:base, :items_have_choice_recipes, items: names.join("، ")) if names.any?
    end
    return unless split && (split_counts || will_save_change_to_split?)

    missing = menu_item_modifier_groups.includes(:menu_item).reject { |link| piece_count_for(link).to_i.positive? }
    errors.add(:base, :items_need_piece_count, items: missing.map { |link| link.menu_item.name }.join("، ")) if missing.any?
  end

  # What was typed, else what is saved. nil for anything but a whole number.
  def piece_count_for(link)
    return link.split_count unless split_counts&.key?(link.menu_item_id)

    Integer(split_counts[link.menu_item_id].to_s.strip, 10, exception: false)
  end

  def save_split_counts
    return unless split

    menu_item_modifier_groups.each do |link|
      link.association(:modifier_group).target = self
      link.update!(split_count: piece_count_for(link))
    end
  end
end
