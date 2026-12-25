# frozen_string_literal: true

# A record whose customer may pay less than the area's delivery fee.
#   delivery_fee_cents          — what the customer is charged
#   delivery_fee_discount_cents — what the area's offer took off
# The standard fee is the two together: what the driver or courier still gets.
module DeliveryFeeDiscount
  extend ActiveSupport::Concern

  included do
    validates :delivery_fee_discount_cents, numericality: { only_integer: true, greater_than_or_equal_to: 0 }
  end

  def standard_delivery_fee_cents
    delivery_fee_cents.to_i + delivery_fee_discount_cents.to_i
  end
end
