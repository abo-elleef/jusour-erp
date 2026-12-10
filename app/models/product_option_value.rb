# frozen_string_literal: true

# One choice of a ProductOption: "A2" of "Shade", "Large" of "Size".
class ProductOptionValue < ApplicationRecord
  audited associated_with: :product_option

  belongs_to :product_option, inverse_of: :product_option_values
  # A value some variant has cannot be removed.
  has_many :ingredient_option_values, dependent: :restrict_with_error

  validates :name, presence: true, length: { maximum: 60 },
    uniqueness: { scope: :product_option_id, case_sensitive: false }
end
