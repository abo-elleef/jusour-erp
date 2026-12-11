# frozen_string_literal: true

# Customer-favour rounding of discounted POS orders: the company's step (0 = off,
# 500 = round the total down to the nearest 5) and, on the cashier discount, the
# part of its amount that is rounding.
class AddPosDiscountRounding < ActiveRecord::Migration[7.1]
  def change
    add_column :company_settings, :pos_discount_rounding_cents, :integer, null: false, default: 0
    add_column :order_discounts, :rounding_cents, :integer, null: false, default: 0
  end
end
