# frozen_string_literal: true

module StorefrontOrders
  # Run every 10 minutes (Heroku Scheduler: rails storefront_orders:sweep_card_payments).
  # The webhook can be missed (Paymob retries, but not forever), so card orders
  # still waiting after a few minutes are asked about directly; unpaid ones
  # expire after a day. Every company, each in its own tenant.
  class SweepCardPayments
    ASK_AFTER = 5.minutes

    def self.call(now: Time.current)
      counts = Hash.new(0)
      Company.where(id: StorefrontOrderRequest.unscoped.where(status: StorefrontOrderRequest::UNPAID_CARD_STATUSES)
                                                   .select(:company_id)).find_each do |company|
        Current.set(company: company) do
          account = PaymentGatewayAccount.paymob
          StorefrontOrderRequest.where(status: StorefrontOrderRequest::UNPAID_CARD_STATUSES)
                                .where(created_at: ..(now - ASK_AFTER)).find_each do |request|
            counts[sweep(request, account, now)] += 1
          end
        end
      end
      counts
    end

    def self.sweep(request, account, now)
      if account&.api_key.present? && request.payment_attempts.positive?
        begin
          transaction = Paymob::Client.new(account).inquire(request.paymob_reference)
          if transaction["id"].present?
            RecordPayment.call(request: request, transaction: transaction, source: "inquiry")
            return :asked unless request.reload.status.in?(StorefrontOrderRequest::UNPAID_CARD_STATUSES)
          end
        rescue Paymob::Error => e
          Rails.logger.info("[paymob] inquiry for #{request.token}: #{e.message}")
        end
      end
      return :waiting if request.created_at > now - StorefrontOrderRequest::CARD_EXPIRY

      request.update!(status: "expired")
      :expired
    end
  end
end
