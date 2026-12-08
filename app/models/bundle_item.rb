# frozen_string_literal: true

# One product in a Bundle, in the product's own (default) unit — the unit its
# selling price is quoted in, so the bundle's list price adds up directly.
class BundleItem < ApplicationRecord
  audited associated_with: :bundle

  belongs_to :bundle, inverse_of: :bundle_items
  belongs_to :ingredient

  validates :quantity, numericality: { only_integer: true, greater_than: 0, less_than_or_equal_to: 9_999 }
end
