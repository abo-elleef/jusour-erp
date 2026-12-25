# frozen_string_literal: true

module OnlineOrders
  # Takes a self-order from the public menu: checks it against the spam guards,
  # prices it on the server (Orders::QuoteService — the browser's prices are never
  # read), and saves it as a pending OnlineOrderRequest for a cashier to accept.
  #
  # No customer is created here; a new phone only becomes a Customer when a
  # cashier accepts its first order. An existing customer is linked so blocks and
  # history apply.
  #
  # staff: a call-center agent sending the order for the customer (channel
  # "call_center"). The branch must take call-center orders (its own switch, not
  # the public-menu hours); the spam guards and the pay-first amount are skipped
  # because a staff member typed it; and it never expires — EscalateJob nudges the
  # branch instead.
  #
  # The same order sent twice gives back the first request instead of a second
  # one: a retry after a lost reply (submission_key, see #already_sent), or the
  # same browser sending the same basket while the first waits (#same_basket).
  class SubmitService
    MAX_PENDING_PER_PHONE = 2
    MAX_PER_PHONE_PER_DAY = 5
    MAX_PER_IP_PER_HOUR = 8
    MIN_SECONDS_ON_PAGE = 3
    SUBMISSION_KEY = /\A[0-9a-f]{32}\z/

    Result = Struct.new(:request, :error, :details, keyword_init: true) do
      def ok? = error.nil?
    end

    def self.call(...)
      new(...).call
    end

    # params: customer_name, phone, fulfillment, delivery_area_id, address, note,
    #         payment_method (one the branch offers; blank = cash),
    #         payment_proof_image (an upload; required when that method is prepaid),
    #         items (array of { menu_item_id | combo_id, modifier_ids, quantity, notes }),
    #         submission_key (the checkout's one-time code, utils/submission_key.js),
    #         website (honeypot — must stay blank), started_at (signed, see .page_stamp),
    #         upsell ({ shown, accepted } rule ids from the popup before checkout)
    # verified_device: the customer's remembered browser (CustomerSignIn), when
    # signed in on the public menu. Its proved phone and customer win over the
    # typed ones, and the request is marked verified_phone for the cashier.
    # visitor_id: the browser's MenuVisitor id, to know the same basket again.
    def initialize(location:, params:, ip: nil, user_agent: nil, now: Time.current, staff: nil, verified_device: nil,
                   visitor_id: nil)
      @location = location
      @staff = staff
      @verified_device = verified_device unless staff
      @visitor_id = visitor_id unless staff
      @params = params.to_h.with_indifferent_access
      @ip = ip
      @user_agent = user_agent.to_s.first(255)
      @now = now
    end

    # Signed render time, so a bot can't fake "the customer spent a while on the page".
    def self.page_stamp(now = Time.current)
      verifier.generate(now.to_i, purpose: :online_order)
    end

    def self.verifier
      Rails.application.message_verifier("online_orders")
    end

    def call
      # Before every other check: the order is in, even if the branch has closed since.
      if (sent = already_sent)
        return Result.new(request: sent)
      end

      if staff?
        return fail(:closed) unless @location.taking_call_center_orders?
      else
        return fail(:closed) unless @location.accepting_online_orders?(@now)
        return fail(:spam) if @params[:website].present? || too_fast?
      end

      @phone = @verified_device&.phone || Phones::EgyptianMobile.normalize(@params[:phone])
      return fail(:invalid_phone) if @phone.nil?
      return fail(:missing_name) if customer_name.blank?

      customer = @verified_device&.customer || FindOrCreateCustomer.lookup(@phone)
      return fail(:blocked) if customer&.blocked?
      if (sent = same_basket)
        return Result.new(request: sent)
      end

      unless staff?
        return fail(:too_many_pending) if recent.pending.where(phone: @phone).count >= MAX_PENDING_PER_PHONE
        return fail(:too_many_today) if recent.where(phone: @phone).where(created_at: @now.beginning_of_day..).count >= MAX_PER_PHONE_PER_DAY
        return fail(:too_many_requests) if @ip.present? && recent.where(ip: @ip, created_at: (@now - 1.hour)..).count >= MAX_PER_IP_PER_HOUR
      end

      fulfillment = @params[:fulfillment].to_s
      return fail(:bad_fulfillment) unless OnlineOrderRequest::FULFILLMENTS.include?(fulfillment)

      area = nil
      if fulfillment == "delivery"
        area = @location.delivery_areas.active.find_by(id: @params[:delivery_area_id])
        return fail(:missing_area) if area.nil?
        return fail(:missing_address) if @params[:address].to_s.strip.blank?
      end

      quote = Orders::QuoteService.call(location: @location, items: items, **DeliveryArea.fee_quote(area, at: @now))
      return fail(:empty_cart) if quote.lines.empty? && quote.errors.empty?
      return fail(:bad_items, quote.errors) unless quote.ok?
      payment = @location.offered_online_payment_methods.find { |m| m.payment_method == payment_method_param }
      return fail(:bad_payment_method) if payment.nil?

      # Above the branch's pay-first amount only a "pay before ordering" method
      # may be used. A branch offering none of those can't take such an order.
      if !staff? && @location.online_prepay_required?(quote.total_cents) && !payment.requires_proof?
        code = @location.online_payment_methods_for(quote.total_cents).any? ? :prepay_required : :too_large
        return fail(code, { "max_cents" => @location.online_max_order_cents })
      end

      proof = @params[:payment_proof_image] if payment.requires_proof?
      if payment.requires_proof?
        return fail(:missing_proof) if proof.blank? || proof.is_a?(String)
        return fail(:bad_proof) unless OnlineOrderRequest.acceptable_proof?(proof)
      end

      # Kept on the request, so changing the settings later doesn't move a promise.
      times = ExpectedTime.new(@location)
      expected = area ? times.for_area(area) : times.for_pickup

      request, repeated = create_once(
        location: @location,
        customer: customer,
        delivery_area: area,
        fulfillment: fulfillment,
        customer_name: customer_name,
        phone: @phone,
        address: (address if fulfillment == "delivery"),
        note: note,
        cart: items,
        quote: quote.snapshot,
        total_cents: quote.total_cents,
        delivery_fee_cents: quote.delivery_fee_cents,
        delivery_fee_discount_cents: quote.delivery_fee_discount_cents,
        eta_min_minutes: expected&.min,
        eta_max_minutes: expected&.max,
        payment_method: payment.payment_method,
        prepaid: payment.requires_proof?,
        payment_proof_image: proof,
        ip: @ip,
        user_agent: @user_agent,
        channel: staff? ? "call_center" : "public",
        verified_phone: @verified_device.present?,
        created_by: @staff,
        upsell: UpsellRule.clean_shown(@params[:upsell] || {}),
        submission_key: submission_key,
        expires_at: (@now + @location.online_accept_timeout_minutes.minutes unless staff?)
      )
      return Result.new(request: request) if repeated

      request.record_check!(:created, now: @now)
      if staff?
        OnlineOrders::EscalateJob.set(wait_until: request.created_at + OnlineOrderRequest::ESCALATE_AFTER)
                                 .perform_later(request.id)
      else
        OnlineOrders::ExpireJob.set(wait_until: request.expires_at).perform_later(request.id)
      end
      OnlineOrders::Broadcast.inbox(@location)
      Result.new(request: request)
    end

    private

    def staff? = @staff.present?

    def fail(code, details = nil)
      Result.new(error: code, details: details)
    end

    # Two sends of one checkout can arrive together, so look again while holding
    # that checkout's lock. Returns [request, was it there already].
    def create_once(attributes)
      return [OnlineOrderRequest.create!(attributes), false] if submission_key.nil?

      OnlineOrderRequest.transaction do
        connection = OnlineOrderRequest.connection
        lock = connection.quote("online_order:#{@location.id}:#{submission_key}")
        connection.execute("SELECT pg_advisory_xact_lock(hashtextextended(#{lock}, 0))")
        sent = already_sent
        sent ? [sent, true] : [OnlineOrderRequest.create!(attributes), false]
      end
    end

    # The request this checkout already made. One that was turned down, cancelled
    # or never answered doesn't count: sending again is then a new try.
    def already_sent
      return if submission_key.nil?

      recent.where(location: @location, submission_key: submission_key, channel: staff? ? "call_center" : "public",
                   created_by: @staff)
            .recent_first.find { |request| %w[pending accepted].include?(request.customer_status) }
    end

    # The same browser's request for exactly this, still waiting for the cashier.
    # A prepaid one is left out: a second screenshot may be the right one.
    def same_basket
      return if @visitor_id.blank?

      delivery = @params[:fulfillment].to_s == "delivery"
      recent.waiting(@now).joins(:menu_visit)
            .where(menu_visits: { visitor_id: @visitor_id })
            .where(location: @location, phone: @phone, channel: "public", prepaid: false,
                   fulfillment: @params[:fulfillment].to_s, payment_method: payment_method_param,
                   delivery_area_id: (@params[:delivery_area_id].presence if delivery),
                   address: (address if delivery), note: note)
            .recent_first.find { |request| request.cart == items }
    end

    def submission_key
      @params[:submission_key].to_s[SUBMISSION_KEY]
    end

    def address = @params[:address].to_s.strip.first(500)
    def note = @params[:note].to_s.strip.first(500).presence

    def recent
      OnlineOrderRequest.where(created_at: (@now - 1.day)..)
    end

    def payment_method_param
      @params[:payment_method].presence || "cash"
    end

    def customer_name
      @params[:customer_name].to_s.strip.first(80)
    end

    def items
      @items ||= Array(@params[:items]).first(Orders::QuoteService::MAX_LINES).map do |raw|
        raw = raw.respond_to?(:permit) ? raw.permit(:menu_item_id, :combo_id, :quantity, :notes, modifier_ids: [], split_quantities: {}).to_h : raw.to_h
        raw = raw.stringify_keys
        # Pieces per option of a split group (4 hot + 8 cold); priced and checked
        # again on accept, since the saved cart goes back through the quote.
        split = raw["split_quantities"].to_h.to_h { |id, n| [id.to_s, n.to_i] }.select { |_, n| n.positive? }
        {
          "menu_item_id" => raw["menu_item_id"].presence, "combo_id" => raw["combo_id"].presence,
          "modifier_ids" => Array(raw["modifier_ids"]).map(&:to_s), "quantity" => raw["quantity"].to_i,
          "split_quantities" => split.presence,
          "notes" => raw["notes"].to_s.strip.first(200).presence
        }.compact
      end
    end

    def too_fast?
      started = self.class.verifier.verified(@params[:started_at].to_s, purpose: :online_order)
      started.nil? || (@now.to_i - started.to_i) < MIN_SECONDS_ON_PAGE
    end
  end
end
