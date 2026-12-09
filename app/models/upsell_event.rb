# frozen_string_literal: true

# One suggestion shown on one order, and whether it was added (accepted_at).
# price_cents is what the suggestion added to the bill. The channel is the
# order's source (pos, offline, call_center, online).
class UpsellEvent < ApplicationRecord
  include Tenantable

  belongs_to :order
  belongs_to :upsell_rule, optional: true
  belongs_to :menu_item
  belongs_to :modifier, optional: true
  belongs_to :user, optional: true
  belongs_to :location, optional: true

  scope :accepted, -> { where.not(accepted_at: nil) }

  # Records what a popup showed and what was added, once the order exists: the
  # offline register at sync, the online menu and the call center when a
  # cashier accepts the request. shown/accepted are rule ids (accepted must be
  # among shown); user is who saw the popup (nil for a customer online). An
  # added suggestion is priced from its line on the order.
  def self.record_shown!(order:, shown:, accepted:, user:, location:, at: Time.current)
    shown = Array(shown).map(&:to_s).uniq.first(UpsellRule::MAX_SHOWN)
    return if shown.empty?

    accepted = Array(accepted).map(&:to_s) & shown
    UpsellRule.where(id: shown).includes(:modifier).find_each do |rule|
      taken = accepted.include?(rule.id)
      price = 0
      if taken
        price = order.order_items.where(menu_item_id: rule.menu_item_id).first&.unit_price_cents.to_i
        price += rule.modifier&.price_adjustment_cents.to_i
      end
      order.upsell_events.create!(upsell_rule: rule, menu_item_id: rule.menu_item_id, modifier_id: rule.modifier_id,
                                  user: user, location: location, price_cents: price, accepted_at: (at if taken))
    end
    order.update_columns(upsell_offered_at: at)
  end
end
