# frozen_string_literal: true

module Paymob
  class Error < StandardError
    # Paymob's own words, without our address and status code — for staff.
    attr_reader :reason

    def initialize(message = nil, reason: nil)
      @reason = reason
      super(message)
    end
  end
  # Paymob didn't answer, or broke while answering: what we asked for may or may
  # not have happened.
  class NoAnswer < Error; end

  # Talks to Paymob Egypt (https://accept.paymob.com) with one company's own
  # keys (PaymentGatewayAccount). Test and live use the same URLs; the keys
  # decide the mode. Card data never touches us: the visitor pays on Paymob's
  # Unified Checkout page.
  #
  # Docs (2026): developers.paymob.com/paymob-docs — Create Intention,
  # Unified Checkout (Redirection), Refund, Transaction Inquiry.
  class Client
    BASE_URL = "https://accept.paymob.com"
    CHECKOUT_URL = "https://eg.checkout.paymob.com/"
    TIMEOUT = 15

    def initialize(account)
      @account = account
    end

    # POST /v1/intention/ — amounts in piasters. Returns the parsed response
    # (id, client_secret, intention_order_id, ...).
    def create_intention(amount_cents:, items:, billing:, reference:, notification_url:, redirection_url:)
      body = {
        amount: amount_cents, currency: "EGP",
        payment_methods: [@account.card_integration_id.to_i],
        items: items, billing_data: billing,
        special_reference: reference,
        notification_url: notification_url, redirection_url: redirection_url
      }
      post("/v1/intention/", body, headers: { "Authorization" => "Token #{@account.secret_key}" })
    end

    def checkout_url(client_secret)
      "#{CHECKOUT_URL}?#{URI.encode_www_form(publicKey: @account.public_key, clientSecret: client_secret)}"
    end

    # The last transaction of the order we sent as special_reference, as
    # Paymob reports it now — the same object a transaction callback carries.
    def inquire(merchant_order_id)
      post("/api/ecommerce/orders/transaction_inquiry",
           { auth_token: auth_token, merchant_order_id: merchant_order_id })
    end

    def refund(transaction_id:, amount_cents:)
      post("/api/acceptance/void_refund/refund", { transaction_id: transaction_id.to_i, amount_cents: amount_cents },
           headers: { "Authorization" => "Token #{@account.secret_key}" })
    end

    # One transaction as Paymob has it now, including what was already refunded
    # (refunded_amount_cents) or voided (is_voided).
    def transaction(transaction_id)
      path = "/api/acceptance/transactions/#{transaction_id.to_i}"
      headers = { "Authorization" => "Bearer #{auth_token}", "Accept" => "application/json" }
      handle(path) { HTTParty.get("#{BASE_URL}#{path}", timeout: TIMEOUT, headers: headers) }
    end

    # Short-lived token for the older APIs (inquiry), from the API key.
    def auth_token
      token = post("/api/auth/tokens", { api_key: @account.api_key })["token"]
      raise Error, "Paymob returned no auth token" if token.blank?

      token
    end

    private

    def post(path, body, headers: {})
      handle(path) do
        HTTParty.post("#{BASE_URL}#{path}", body: body.to_json, timeout: TIMEOUT,
                      headers: { "Content-Type" => "application/json", "Accept" => "application/json" }.merge(headers))
      end
    end

    def handle(path)
      response = yield
      parsed = response.parsed_response
      parsed = {} unless parsed.is_a?(Hash)
      return parsed if response.success?

      error = response.code >= 500 ? NoAnswer : Error
      reason = error_text(parsed, response)
      raise error.new("Paymob #{path} failed (HTTP #{response.code}): #{reason}", reason: reason)
    rescue Net::OpenTimeout, Net::ReadTimeout, SocketError, EOFError, Errno::ECONNREFUSED, Errno::ECONNRESET,
           OpenSSL::SSL::SSLError => e
      raise NoAnswer, "Paymob #{path} unreachable: #{e.class}"
    end

    def error_text(parsed, response)
      (parsed["detail"] || parsed["message"] || parsed.presence&.to_json || response.body.to_s).to_s.first(300)
    end
  end
end
