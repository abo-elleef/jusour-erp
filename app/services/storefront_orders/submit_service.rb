# frozen_string_literal: true

module StorefrontOrders
  # Takes a basket sent from the public storefront: checks the spam guards (the
  # same ones as the restaurant menu, OnlineOrders::SubmitService), prices it on
  # the server, and saves a pending_review StorefrontOrderRequest for sales.
  #
  # No customer and no invoice are created here — both happen when sales
  # converts the request (ConvertService), so spam leaves nothing behind.
  class SubmitService
    MAX_PENDING_PER_PHONE = 3
    MAX_PER_PHONE_PER_DAY = 6
    MAX_PER_IP_PER_HOUR = 8
    MIN_SECONDS_ON_PAGE = 3

    Result = Struct.new(:request, :error, :details, keyword_init: true) do
      def ok? = error.nil?
    end

    def self.call(...) = new(...).call

    # Signed render time, so a bot can't fake "the visitor spent a while on the page".
    def self.page_stamp(now = Time.current)
      verifier.generate(now.to_i, purpose: :storefront_order)
    end

    def self.verifier
      Rails.application.message_verifier("storefront_orders")
    end

    # params: customer_name, phone, email, location_id, fulfillment, delivery_area_id,
    #         address, note, payment_choice (cash | cash_on_delivery | method | card),
    #         sales_payment_method_id, payment_proof_image, accept_terms,
    #         items ([{ listing_id, quantity }]), website (honeypot), started_at
    def initialize(storefront:, params:, ip: nil, user_agent: nil, now: Time.current)
      @storefront = storefront
      @params = params.to_h.with_indifferent_access
      @ip = ip
      @user_agent = user_agent.to_s.first(255)
      @now = now
    end

    def call
      return fail(:closed) unless @storefront.taking_orders?
      return fail(:spam) if @params[:website].present? || too_fast?

      @phone = Phones::EgyptianMobile.normalize(@params[:phone])
      return fail(:invalid_phone) if @phone.nil?
      return fail(:missing_name) if customer_name.blank?
      return fail(:terms_not_accepted) unless ActiveModel::Type::Boolean.new.cast(@params[:accept_terms])

      customer = OnlineOrders::FindOrCreateCustomer.lookup(@phone)
      return fail(:blocked) if customer&.blocked?
      return fail(:too_many_pending) if recent.where(status: %w[pending_review awaiting_payment]).where(phone: @phone).count >= MAX_PENDING_PER_PHONE
      return fail(:too_many_today) if recent.where(phone: @phone, created_at: @now.beginning_of_day..).count >= MAX_PER_PHONE_PER_DAY
      return fail(:too_many_requests) if @ip.present? && recent.where(ip: @ip, created_at: (@now - 1.hour)..).count >= MAX_PER_IP_PER_HOUR

      location = @storefront.order_locations.find_by(id: @params[:location_id])
      return fail(:missing_branch) if location.nil?

      fulfillment = @params[:fulfillment].to_s
      return fail(:bad_fulfillment) unless StorefrontOrderRequest::FULFILLMENTS.include?(fulfillment)

      area = nil
      if fulfillment == "delivery"
        area = StorefrontOrders.delivery_areas_for(location).find_by(id: @params[:delivery_area_id])
        return fail(:missing_area) if area.nil?
        return fail(:missing_address) if address.blank?
      end

      quote = QuoteService.call(storefront: @storefront, items: @params[:items], **DeliveryArea.fee_quote(area, at: @now))
      return fail(:empty_cart) if quote.lines.empty? && quote.errors.empty?
      return fail(:bad_items, quote.errors) unless quote.ok?

      choice, method = payment_for(fulfillment)
      return fail(:bad_payment) if choice.nil?
      return fail(:missing_email) if choice == "card" && email.blank?

      proof = @params[:payment_proof_image] if method&.requires_proof_image?
      if method&.requires_proof_image?
        return fail(:missing_proof) if proof.blank? || proof.is_a?(String)
        return fail(:bad_proof) unless StorefrontOrderRequest.acceptable_proof?(proof)
      end

      request = StorefrontOrderRequest.create!(
        storefront: @storefront, location: location, customer: customer,
        delivery_area: area, shipping_company: area&.shipping_company,
        fulfillment: fulfillment, address: (address if fulfillment == "delivery"),
        customer_name: customer_name, phone: @phone, email: email,
        note: @params[:note].to_s.strip.first(500).presence,
        status: (choice == "card" ? "awaiting_payment" : "pending_review"),
        payment_choice: choice, sales_payment_method: method, payment_proof_image: proof,
        cart: quote.lines.map { |l| l.slice("listing_id", "quantity") },
        quote: quote.snapshot, subtotal_cents: quote.subtotal_cents,
        delivery_fee_cents: quote.delivery_fee_cents,
        delivery_fee_discount_cents: quote.delivery_fee_discount_cents, total_cents: quote.total_cents,
        ip: @ip, user_agent: @user_agent
      )
      # A card order reaches staff only once it is paid (AutoConfirm).
      NotifyService.received(request) unless request.card_payment?
      Result.new(request: request)
    end

    private

    def fail(code, details = nil)
      Result.new(error: code, details: details)
    end

    def recent
      StorefrontOrderRequest.where(created_at: (@now - 1.day)..)
    end

    # Cash goes with how the goods travel: at the branch for pickup, to the
    # courier for delivery. A named method works either way.
    def payment_for(fulfillment)
      case @params[:payment_choice].to_s
      when "cash" then ["cash", nil] if fulfillment == "pickup"
      when "cash_on_delivery" then ["cash_on_delivery", nil] if fulfillment == "delivery"
      when "method"
        method = StorefrontOrders.payment_methods.find_by(id: @params[:sales_payment_method_id])
        ["method", method] if method
      when "card"
        account = PaymentGatewayAccount.card_ready
        ["card", account.sales_payment_method] if account
      end
    end

    def customer_name = @params[:customer_name].to_s.strip.first(80)
    def address = @params[:address].to_s.strip.first(500)

    def email
      value = @params[:email].to_s.strip.first(120)
      value if value.match?(URI::MailTo::EMAIL_REGEXP)
    end

    def too_fast?
      started = self.class.verifier.verified(@params[:started_at].to_s, purpose: :storefront_order)
      started.nil? || (@now.to_i - started.to_i) < MIN_SECONDS_ON_PAGE
    end
  end
end
