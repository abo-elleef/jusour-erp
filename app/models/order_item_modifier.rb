# frozen_string_literal: true

class OrderItemModifier < ApplicationRecord
  belongs_to :order_item
  belongs_to :modifier

  monetize :price_adjustment_cents, allow_nil: false

  # How many of the item's pieces got this option (split groups: 4 hot of
  # 12). Every other choice is 1.
  validates :quantity, numericality: { only_integer: true, greater_than: 0 }
end
