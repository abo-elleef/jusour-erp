# frozen_string_literal: true

module StorefrontOrders
  # The visitor is back from Paymob's page but the webhook hasn't landed yet
  # (or never will — a local machine Paymob can't reach). Ask Paymob directly;
  # the tracking page refreshes until the order changes.
  class InquireJob < ApplicationJob
    queue_as :default

    def perform(request_id)
      request = StorefrontOrderRequest.unscoped_by_company.find_by(id: request_id)
      return if request.nil?

      Current.set(company: request.company) do
        next unless request.status.in?(StorefrontOrderRequest::UNPAID_CARD_STATUSES)

        account = PaymentGatewayAccount.paymob
        next if account&.api_key.blank?

        transaction = Paymob::Client.new(account).inquire(request.paymob_reference)
        RecordPayment.call(request: request, transaction: transaction, source: "inquiry") if transaction["id"].present?
      rescue Paymob::Error => e
        Rails.logger.info("[paymob] inquiry for #{request.token}: #{e.message}")
      end
    end
  end
end
