# frozen_string_literal: true

module MenuVisits
  # Notes on a visitor's current visit why their checkout may stop: pickup or
  # delivery, the last checkout field touched, and a refusal they were shown.
  # Names and codes from MenuVisit's lists only; anything else is dropped, so
  # nothing a customer typed can be stored. Never starts a visit: the steps do
  # (MenuVisits::Recorder). Returns the visit, or nil when nothing was noted.
  class CheckoutRecorder
    def self.call(location:, visitor_id:, fulfillment: nil, field: nil, refusal: nil, now: Time.current)
      fulfillment = nil unless OnlineOrderRequest::FULFILLMENTS.include?(fulfillment)
      field = nil unless MenuVisit::CHECKOUT_FIELDS.include?(field)
      refusal = refusal.to_s.presence_in(MenuVisit::REFUSALS)
      return unless fulfillment || field || refusal

      MenuVisit.transaction(requires_new: true) do
        visit = MenuVisit.current_for(location: location, visitor_id: visitor_id, now: now).lock.first
        next unless visit

        # Switching between pickup and delivery leaves an earlier refusal behind.
        visit.last_refusal = nil if fulfillment && fulfillment != visit.fulfillment
        visit.fulfillment = fulfillment if fulfillment
        visit.last_field = field if field
        if refusal
          visit.refusals = visit.refusals.merge(refusal => visit.refusals[refusal].to_i + 1)
          # Being asked for a choice in the item popup says nothing about the checkout.
          visit.last_refusal = refusal unless refusal == MenuVisit::ITEM_REFUSAL
        end
        visit.last_seen_at = now
        visit.save!
        visit
      end
    end
  end
end
