# frozen_string_literal: true

module Public
  # Storefront checkout (distribution companies): the basket page, a server-side
  # price check, sending the order, and the visitor's tracking page. The basket
  # itself lives in the visitor's browser; every price is worked out here.
  # See StorefrontOrders::SubmitService for the spam guards.
  class StorefrontOrdersController < StorefrontBaseController
    before_action :require_taking_orders, except: :show

    def new
      @locations = @storefront.order_locations.to_a
      @areas_by_location = @locations.index_with { |location| StorefrontOrders.delivery_areas_for(location).to_a }
      @payment_methods = StorefrontOrders.payment_methods.to_a
      @page_stamp = StorefrontOrders::SubmitService.page_stamp
      @policy_pages = @live_pages.select { |page| %w[terms privacy delivery_returns].include?(page.slot) }
    end

    # Prices the basket (and the delivery fee of the chosen area); saves nothing.
    def quote
      area = selected_area
      result = StorefrontOrders::QuoteService.call(storefront: @storefront, items: items_param,
                                                   delivery_fee_cents: area&.fee_cents.to_i)
      render json: {
        lines: result.lines.map { |line| line.merge("unit_price" => money(line["unit_price_cents"]), "line_total" => money(line["line_total_cents"])) },
        unavailable: result.errors.map { |e| e["listing_id"] },
        subtotal: money(result.subtotal_cents), delivery_fee: money(result.delivery_fee_cents),
        total: money(result.total_cents), total_cents: result.total_cents
      }
    end

    def create
      result = StorefrontOrders::SubmitService.call(storefront: @storefront, params: order_params,
                                                    ip: request.remote_ip, user_agent: request.user_agent)
      if result.ok?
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
    end

    private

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
