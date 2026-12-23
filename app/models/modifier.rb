# frozen_string_literal: true

class Modifier < ApplicationRecord
  include Tenantable
  include MoneyInputs

  money_input :price_adjustment_cents

  # Shown on the group's History tab (ModifierGroup#full_history).
  audited associated_with: :modifier_group, except: %i[modifier_group_id company_id]
  # ModifierRecipe changes.
  has_associated_audits

  belongs_to :modifier_group
  has_many :order_item_modifiers, dependent: :restrict_with_error
  has_many :modifier_recipes, dependent: :destroy
  has_many :menu_promos, dependent: :destroy
  has_many :upsell_rules, dependent: :destroy
  has_many :upsell_events, dependent: :delete_all
  has_many :ingredients, through: :modifier_recipes

  monetize :price_adjustment_cents, allow_nil: false

  # An empty price box means no extra charge.
  before_validation { self.price_adjustment_cents ||= 0 }
  before_create :place_last, if: -> { position.nil? }

  validates :name, presence: true

  # Inactive: hidden from the POS, the offline register, the public menu and the
  # call center, and refused on new lines. Old orders still point at it, which is
  # why an ordered option is deactivated rather than deleted.
  scope :active, -> { where(active: true) }
  validates :price_adjustment_cents, numericality: { only_integer: true }

  private

  # A new option goes to the end of a list that was put in order by hand. With
  # no order set yet the list sorts by price, and the new one just joins it.
  def place_last
    positions = self.class.where(modifier_group_id: modifier_group_id).pluck(:position)
    self.position = positions.max + 1 if positions.any? && positions.none?(&:nil?)
  end

  def assign_company
    self.company ||= modifier_group&.company || Current.company
  end
end
