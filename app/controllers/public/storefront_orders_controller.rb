# frozen_string_literal: true

module Public
  # Storefront checkout (distribution companies): the basket page, a server-side
  # price check, sending the order, and the visitor's tracking page. The basket
  # itself lives in the visitor's browser; every price is worked out here.
  # See StorefrontOrders::SubmitService for the spam guards.
  class StorefrontOrdersController < StorefrontBaseController
    include HiddenFromSearch

    before_action :require_taking_orders, except: %i[show pay]

    def new
      @locations = @storefront.order_locations.to_a
      @areas_by_location = @locations.index_with { |location| StorefrontOrders.delivery_areas_for(location).to_a }
      @payment_methods = StorefrontOrders.payment_methods.to_a
      @card_account = PaymentGatewayAccount.card_ready
      @page_stamp = StorefrontOrders::SubmitService.page_stamp
      @policy_pages = @live_pages.select { |page| %w[terms privacy delivery_returns].include?(page.slot) }
    end

    # Prices the basket (and the delivery fee of the chosen area); saves nothing.
    def quote
      area = selected_area
      result = StorefrontOrders::QuoteService.call(storefront: @storefront, items: items_param,
                                                   **DeliveryArea.fee_quote(area))
      render json: {
        lines: result.lines.map { |line| line.merge("unit_price" => money(line["unit_price_cents"]), "line_total" => money(line["line_total_cents"])) },
        unavailable: result.errors.map { |e| e["listing_id"] },
        subtotal: money(result.subtotal_cents), delivery_fee: money(result.delivery_fee_cents),
        delivery_fee_before: (money(result.delivery_fee_cents + result.delivery_fee_discount_cents) if result.delivery_fee_discount_cents.positive?),
        total: money(result.total_cents), total_cents: result.total_cents
      }
    end

    def create
      result = StorefrontOrders::SubmitService.call(storefront: @storefront, params: order_params,
                                                    ip: request.remote_ip, user_agent: request.user_agent)
      if result.ok? && result.request.card_payment?
        payment = start_card_payment(result.request)
        # The order is saved either way; if Paymob can't open the payment now,
        # its tracking page says so and offers to try again.
        flash[:alert] = t("public.storefront.order.card_unavailable") unless payment.ok?
        url = payment.ok? ? payment.checkout_url : storefront_route(:order, token: result.request.token)
        render json: { url: url, token: result.request.token,
                       tracking_url: storefront_route(:order, token: result.request.token) }, status: :created
      elsif result.ok?
        render json: { url: storefront_route(:order, token: result.request.token), token: result.request.token },
               status: :created
      else
        render json: { error: result.error, message: t("public.storefront.checkout.errors.#{result.error}") },
               status: :unprocessable_content
      end
    end

    def show
      @order_request = StorefrontOrderRequest.includes(:location, :delivery_area, :sales_payment_method, :customer_invoice)
                                             .find_by!(token: params[:token])
      # Paymob sends the visitor back here with the transaction in the query.
      @waiting_for_paymob = @order_request.awaiting_payment? && @order_request.payment_attempts.positive? &&
                            params[:id].present?
      # Back from Paymob's page (it appends the transaction to the URL): ask
      # Paymob directly in case its webhook is late. Display only — the order
      # changes on the webhook or that server-to-server answer, never on these
      # query parameters.
      ask_paymob(@order_request) if @waiting_for_paymob
    end

    # "Pay now" / "Try again" on the tracking page of an unpaid card order.
    def pay
      order_request = StorefrontOrderRequest.find_by!(token: params[:token])
      payment = start_card_payment(order_request)
      if payment.ok?
        redirect_to payment.checkout_url, allow_other_host: true
      else
        redirect_to storefront_route(:order, token: order_request.token),
                    alert: t("public.storefront.order.card_unavailable")
      end
    end

    private

    # At most every 15 seconds per order, however often the page refreshes.
    def ask_paymob(order_request)
      key = "storefront_orders/inquire/#{order_request.id}"
      return if Rails.cache.read(key)

      Rails.cache.write(key, true, expires_in: 15.seconds)
      StorefrontOrders::InquireJob.perform_later(order_request.id)
    end

    def start_card_payment(order_request)
      StorefrontOrders::StartCardPayment.call(
        request: order_request,
        notification_url: "#{callback_base_url}#{paymob_webhook_path(company_slug: @company.slug)}",
        redirection_url: "#{request.base_url}#{storefront_route(:order, token: order_request.token)}"
      )
    end

    # Paymob must reach the webhook from the internet. Locally, set
    # PAYMOB_CALLBACK_BASE_URL to a tunnel (https://xyz.ngrok.app).
    def callback_base_url
      ENV["PAYMOB_CALLBACK_BASE_URL"].presence || request.base_url
    end

    def require_taking_orders
      raise ActiveRecord::RecordNotFound unless @storefront.taking_orders?
    end

    def selected_area
      location = @storefront.order_locations.find_by(id: params[:location_id])
      return if location.nil? || params[:fulfillment] != "delivery"

      StorefrontOrders.delivery_areas_for(location).find_by(id: params[:delivery_area_id])
    end

    def items_param
      Array(params[:items]).map { |item| item.respond_to?(:permit) ? item.permit(:listing_id, :quantity).to_h : item }
    end

    def order_params
      params.permit(:customer_name, :phone, :email, :location_id, :fulfillment, :delivery_area_id, :address, :note,
                    :payment_choice, :sales_payment_method_id, :payment_proof_image, :accept_terms, :website,
                    :started_at).to_h.merge(items: items_param)
    end

    def money(cents) = helpers.format_money(cents)
  end
end
