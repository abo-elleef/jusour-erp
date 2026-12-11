# frozen_string_literal: true

# One discount on an order. Three kinds share the table:
#   promo   — a menu promo on one line (menu_promo_id, order_item_id)
#   coupon  — a DiscountRule code (discount_rule_id)
#   cashier — typed at the register (applied_by_id): a percentage or an amount
#             off the whole order, at most one per order
#             (Discounts::CashierDiscountService).
class OrderDiscount < ApplicationRecord
  TYPES = %w[percentage fixed_amount].freeze

  belongs_to :order
  belongs_to :discount_rule, optional: true
  belongs_to :menu_promo, optional: true
  belongs_to :order_item, optional: true
  belongs_to :applied_by, class_name: "User", optional: true

  monetize :amount_cents

  validates :description, :amount_cents, presence: true
  validates :discount_type, inclusion: { in: TYPES }, allow_nil: true

  scope :promos, -> { where.not(menu_promo_id: nil) }
  scope :cashier, -> { where.not(applied_by_id: nil) }
  scope :not_cashier, -> { where(applied_by_id: nil) }

  def cashier?
    applied_by_id.present?
  end

  def percentage?
    discount_type == "percentage"
  end
end
