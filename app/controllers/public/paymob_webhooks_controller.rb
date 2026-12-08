# frozen_string_literal: true

module Public
  # Paymob's transaction-processed callback for one company's card orders:
  # POST /webhooks/paymob/:company_slug?hmac=... with { type: "TRANSACTION", obj: {...} }.
  #
  # Nothing is trusted until the HMAC checks out with that company's own HMAC
  # secret. The order is found by special_reference (merchant_order_id), which
  # we set to "<token>.<attempt>". Always 200 once verified, so Paymob stops
  # retrying — anything that can't be booked parks the order as needs_attention.
  class PaymobWebhooksController < ActionController::Base
    skip_forgery_protection

    def create
      company = Company.find_by(slug: params[:company_slug], active: true)
      return head(:not_found) if company.nil?

      Current.set(company: company) do
        account = PaymentGatewayAccount.paymob
        obj = transaction_object
        unless account && Paymob::Hmac.valid?(obj, params[:hmac], account.hmac_secret)
          Rails.logger.warn("[paymob] rejected callback for #{company.slug}: bad HMAC")
          next head(:unauthorized)
        end
        next head(:ok) unless payload["type"].to_s.upcase == "TRANSACTION"

        token = StorefrontOrderRequest.token_from_paymob_reference(obj.dig("order", "merchant_order_id"))
        request = StorefrontOrderRequest.find_by(token: token) if token
        if request.nil?
          Rails.logger.warn("[paymob] callback for unknown order #{obj.dig('order', 'merchant_order_id').inspect}")
          next head(:ok)
        end

        StorefrontOrders::RecordPayment.call(request: request, transaction: obj, source: "webhook")
        head :ok
      end
    end

    private

    def payload
      @payload ||= JSON.parse(request.raw_post.presence || "{}")
    rescue JSON::ParserError
      @payload = {}
    end

    def transaction_object
      obj = payload["obj"]
      obj.is_a?(Hash) ? obj : {}
    end
  end
end
