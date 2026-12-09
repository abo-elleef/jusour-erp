# frozen_string_literal: true

# One suggestion shown on one order at the POS, and whether the cashier added
# it (accepted_at). price_cents is what the suggestion added to the bill.
class UpsellEvent < ApplicationRecord
  include Tenantable

  belongs_to :order
  belongs_to :upsell_rule, optional: true
  belongs_to :menu_item
  belongs_to :modifier, optional: true
  belongs_to :user, optional: true
  belongs_to :location, optional: true

  scope :accepted, -> { where.not(accepted_at: nil) }
end
