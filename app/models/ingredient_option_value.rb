# frozen_string_literal: true

# A variant product's value for one option of its family: "Parion A2" has
# Shade = A2. At most one per option (unique index).
class IngredientOptionValue < ApplicationRecord
  belongs_to :ingredient, inverse_of: :ingredient_option_values
  belongs_to :product_option
  belongs_to :product_option_value

  validates :product_option_id, uniqueness: { scope: :ingredient_id }
  validate :value_matches_option
  validate :option_in_ingredient_family

  before_validation { self.product_option_id ||= product_option_value&.product_option_id }

  private

  def value_matches_option
    return if product_option_value.nil? || product_option_value.product_option_id == product_option_id

    errors.add(:product_option_value, :invalid)
  end

  def option_in_ingredient_family
    return if product_option.nil? || ingredient.nil?
    # Saved rows of a product changing family are dropped by the product's save.
    return if persisted? && ingredient.will_save_change_to_product_family_id?
    return if product_option.product_family_id == ingredient.product_family_id

    errors.add(:product_option, :invalid)
  end
end
