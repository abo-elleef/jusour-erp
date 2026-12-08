# frozen_string_literal: true

module StorefrontOrders
  # Opens a Paymob payment for a card order and returns the Unified Checkout
  # URL to send the visitor to. Every attempt (first try, "pay again") is a new
  # Paymob intention with its own special_reference (token.attempt), so a late
  # callback from an older attempt still finds this order.
  #
  # notification_url: where Paymob POSTs the signed result (our webhook).
  # redirection_url: where the visitor lands afterwards (the tracking page) —
  # for display only; the order changes only on the webhook or an inquiry.
  class StartCardPayment
    Result = Struct.new(:checkout_url, :error, keyword_init: true) do
      def ok? = error.nil?
    end

    def self.call(...) = new(...).call

    def initialize(request:, notification_url:, redirection_url:)
      @request = request
      @notification_url = notification_url
      @redirection_url = redirection_url
    end

    def call
      return Result.new(error: :not_payable) unless @request.card_payment? &&
                                                    StorefrontOrderRequest::UNPAID_CARD_STATUSES.include?(@request.status)

      account = PaymentGatewayAccount.card_ready
      return Result.new(error: :card_unavailable) if account.nil?

      @request.with_lock do
        @request.update!(payment_attempts: @request.payment_attempts + 1)
      end
      client = Paymob::Client.new(account)
      intention = client.create_intention(
        amount_cents: @request.total_cents, items: items, billing: billing,
        reference: @request.paymob_reference,
        notification_url: @notification_url, redirection_url: @redirection_url
      )
      @request.update!(status: "awaiting_payment", paymob_intention_id: intention["id"],
                       paymob_order_id: intention["intention_order_id"]&.to_s)
      @request.record_payment_event!("kind" => "intention", "attempt" => @request.payment_attempts,
                                     "intention_id" => intention["id"])
      Result.new(checkout_url: client.checkout_url(intention["client_secret"]))
    rescue Paymob::Error => e
      Rails.logger.warn("[paymob] intention failed for #{@request.token}: #{e.message}")
      @request.record_payment_event!("kind" => "intention_failed", "error" => e.message.first(300))
      Result.new(error: :card_unavailable)
    end

    private

    # One item per line with quantity 1 at the line total, plus the delivery
    # fee — so the items always add up to the amount exactly as Paymob checks.
    def items
      lines = @request.lines.map do |line|
        name = "#{line['name']} × #{line['quantity']}"
        { name: name.first(50), amount: line["line_total_cents"].to_i, quantity: 1 }
      end
      if @request.delivery_fee_cents.positive?
        lines << { name: I18n.t("public.storefront.checkout.delivery_fee", locale: :en).first(50),
                   amount: @request.delivery_fee_cents, quantity: 1 }
      end
      lines
    end

    def billing
      first, last = @request.customer_name.to_s.strip.split(/\s+/, 2)
      {
        first_name: first.to_s.first(50), last_name: (last.presence || first).to_s.first(50),
        email: @request.email, phone_number: "+2#{@request.phone}",
        street: @request.address.presence || "NA", building: "NA", floor: "NA", apartment: "NA",
        city: @request.delivery_area&.name || @request.location.name, country: "EG"
      }
    end
  end
end
