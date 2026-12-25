# frozen_string_literal: true

module StorefrontOrders
  # Gives back a card payment that no invoice covers: a wrong amount, a payment
  # on a closed order, an invoice that couldn't be created, or a second payment
  # for an order already paid. Nothing was booked for that money, so there is
  # nothing to undo here. A payment behind a live invoice goes back through
  # CancelPaidInvoice instead.
  class RefundOrder
    def self.call(request:, user:)
      target = request.refund_target
      return RefundPayment::Result.new(error: :nothing_to_refund) if target.nil?

      result = RefundPayment.call(request: request, user: user, **target)
      request.with_lock { request.close_after_refund! } if result.ok?
      result
    end
  end
end
