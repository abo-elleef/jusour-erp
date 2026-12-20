# frozen_string_literal: true

class MenuItemModifierGroup < ApplicationRecord
  belongs_to :menu_item
  belongs_to :modifier_group
  # This group's choice in the item's standard version (Inventory::VersionComparison).
  # Display only: what is sold and deducted never reads it.
  belongs_to :standard_modifier, class_name: "Modifier", optional: true

  validates :modifier_group_id, uniqueness: { scope: :menu_item_id }
  validate :matrix_group_is_single_choice
  # A split group needs to know how many pieces this item spreads across its
  # options; any other group has no count.
  validates :split_count, numericality: { only_integer: true, greater_than: 0 }, if: :split?
  validate :matrix_group_is_not_split
  validate :standard_modifier_is_in_group
  before_validation { self.split_count = nil unless split? }

  def split?
    modifier_group&.split?
  end

  # The combination recipes are keyed on the ticked groups' options, so a
  # change to which groups are ticked leaves them describing combinations that
  # no longer exist: start the item's matrix over.
  after_commit :clear_combination_recipes, on: %i[update destroy], if: :matrix_changed?

  private

  # Split options are counted per piece; a matrix row is one fixed recipe per
  # choice, so the two cannot be combined.
  def matrix_group_is_not_split
    errors.add(:recipe_matrix, :split_group) if recipe_matrix && split?
  end

  # A multi-select group would need a row per subset of its options; those
  # groups stay add-on-top.
  def matrix_group_is_single_choice
    errors.add(:recipe_matrix, :single_choice_only) if recipe_matrix && modifier_group&.multi_select
  end

  def standard_modifier_is_in_group
    return if standard_modifier.nil? || standard_modifier.modifier_group_id == modifier_group_id

    errors.add(:standard_modifier, :invalid)
  end

  def matrix_changed?
    destroyed? ? recipe_matrix : saved_change_to_recipe_matrix?
  end

  def clear_combination_recipes
    CombinationRecipe.unscoped.where(menu_item_id: menu_item_id).destroy_all
  end
end
