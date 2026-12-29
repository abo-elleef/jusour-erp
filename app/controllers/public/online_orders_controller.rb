# frozen_string_literal: true

module Public
  # Customer self-ordering from the public branch menu. Everything is priced on
  # the server; see OnlineOrders::SubmitService for the spam guards.
  class OnlineOrdersController < ApplicationController
    include PublicMenuScoped
    include HiddenFromSearch
    include OnlineOrderParams
    include MenuVisitor

    before_action :set_location, except: :show
    before_action :set_request, only: :show

    # Checkout preview: prices the cart and the delivery fee, saves nothing.
    def quote
      render_quote(@location, limits: ->(total_cents) { checkout_limits(total_cents) })
    end

    def create
      result = OnlineOrders::SubmitService.call(
        location: @location,
        params: order_params,
        ip: request.remote_ip,
        user_agent: request.user_agent,
        verified_device: current_menu_device,
        visitor_id: cookies.signed[menu_visitor_cookie].presence
      )
      if result.ok?
        visit = record_menu_visit(@location, step: "sent")
        result.request.update_columns(menu_visit_id: visit.id) if visit && result.request.menu_visit_id.nil?
        render json: { url: public_online_order_path(company_slug: @company.slug, token: result.request.token) },
               status: :created
      else
        record_menu_checkout(@location, refusal: result.error)
        render json: { error: result.error, message: online_order_error_message(result) }, status: :unprocessable_content
      end
    end

    # json: what the open page asks every few seconds (order_tracking_controller.js).
    def show
      @location = @request.location
      respond_to do |format|
        format.html
        format.json do
          response.headers["Cache-Control"] = "no-store"
          render json: { version: @request.tracking_version }
        end
      end
    end

    private

    def set_request
      @request = OnlineOrderRequest.includes(:location, :order, :delivery_area).find_by!(token: params[:token])
    end

    # Same rule as OnlineOrders::SubmitService (the amount itself allows every
    # method), shown in the checkout so the customer learns it before typing
    # their details. prepay_only: the checkout offers only the "pay before
    # ordering" methods. over_limit: the branch offers none, so Send is held.
    def checkout_limits(total_cents)
      return {} unless @location.online_prepay_required?(total_cents)

      max = helpers.format_money(@location.online_max_order_cents)
      if @location.online_payment_methods_for(total_cents).any?
        { prepay_only: true, prepay_note: t("public.online_order.payment.prepay_required", max: max) }
      else
        { over_limit: t("public.online_order.errors.too_large", max: max) }
      end
    end
  end
end
