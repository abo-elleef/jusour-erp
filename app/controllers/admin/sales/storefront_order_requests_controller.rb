# frozen_string_literal: true

module Admin
  module Sales
    # Baskets sent from the storefront. A reviewer (StorefrontOrders.reviewer?)
    # converts one into a draft customer invoice — then finishes it on the normal
    # invoice page — or rejects it with a reason the visitor sees.
    class StorefrontOrderRequestsController < BaseController
      before_action { require_feature!(:storefront) }
      before_action :require_reviewer
      before_action :set_request, only: %i[show convert reject retry_confirm refund]

      INDEX_SORTS = {
        "created" => "storefront_order_requests.created_at",
        "customer" => "storefront_order_requests.customer_name",
        "branch" => "locations.name",
        "total" => "storefront_order_requests.total_cents",
        "status" => "storefront_order_requests.status"
      }.freeze

      def index
        @sort = INDEX_SORTS.key?(params[:sort]) ? params[:sort] : "created"
        @sort_direction = params[:dir].in?(%w[asc desc]) ? params[:dir] : (@sort.in?(%w[created total]) ? "desc" : "asc")
        @status = params[:status].presence_in(StorefrontOrderRequest::STATUSES)
        @query = params[:q].to_s.strip.presence

        scope = StorefrontOrderRequest.left_joins(:location)
                                      .includes(:location, :sales_payment_method, :customer_invoice, :customer)
        if @query
          like = "%#{StorefrontOrderRequest.sanitize_sql_like(@query)}%"
          scope = scope.where("storefront_order_requests.customer_name ILIKE :q OR storefront_order_requests.phone ILIKE :q", q: like)
        end
        @status_counts = scope.unscope(:includes).group("storefront_order_requests.status").count
        @all_count = @status_counts.values.sum
        scope = scope.where(status: @status) if @status
        scope = scope.order(Arel.sql("#{INDEX_SORTS.fetch(@sort)} #{@sort_direction} NULLS LAST, storefront_order_requests.created_at DESC"))
        @pagy, @requests = pagy(:offset, scope, limit: 50)
      end

      def show
        @same_phone = @order_request.same_phone_requests.includes(:customer_invoice).limit(10)
      end

      def convert
        result = ::StorefrontOrders::ConvertService.call(request: @order_request, user: current_user)
        if result.ok?
          redirect_to edit_admin_sales_customer_invoice_path(result.invoice),
                      notice: t("sales.storefront_orders.flash.converted", number: result.invoice.invoice_number)
        else
          message = result.details.present? ? Array(result.details).to_sentence : t("sales.storefront_orders.errors.#{result.error}")
          redirect_to admin_sales_storefront_order_request_path(@order_request), alert: message
        end
      end

      def reject
        result = ::StorefrontOrders::RejectService.call(request: @order_request, user: current_user,
                                                        reason: params[:reject_reason], note: params[:reject_note])
        if result.ok?
          redirect_to admin_sales_storefront_order_requests_path, notice: t("sales.storefront_orders.flash.rejected")
        else
          redirect_to admin_sales_storefront_order_request_path(@order_request),
                      alert: t("sales.storefront_orders.errors.#{result.error}")
        end
      end

      # A paid card order whose invoice failed to save or confirm: try again once
      # the cause is fixed (a product's unit, the Paymob treasury, ...).
      def retry_confirm
        unless @order_request.needs_attention? &&
               @order_request.attention_reason.in?(StorefrontOrderRequest::RETRYABLE_REASONS)
          return redirect_to admin_sales_storefront_order_request_path(@order_request),
                             alert: t("sales.storefront_orders.errors.not_pending")
        end

        invoice = ::StorefrontOrders::AutoConfirm.call(request: @order_request)
        if invoice
          redirect_to admin_sales_customer_invoice_path(invoice),
                      notice: t("sales.storefront_orders.flash.confirmed", number: invoice.invoice_number)
        else
          redirect_to admin_sales_storefront_order_request_path(@order_request),
                      alert: t("sales.storefront_orders.errors.retry_failed")
        end
      end

      # Card money that no invoice covers goes back to the customer.
      def refund
        unless current_user.can?("orders:refund")
          return redirect_to admin_sales_storefront_order_request_path(@order_request), alert: t("flash.access_denied")
        end

        result = ::StorefrontOrders::RefundOrder.call(request: @order_request, user: current_user)
        redirect_to admin_sales_storefront_order_request_path(@order_request),
                    result.ok? ? { notice: t("sales.storefront_orders.flash.refunded") } : { alert: result.message }
      end

      private

      def require_reviewer
        return if ::StorefrontOrders.reviewer?(current_user)

        flash[:alert] = t("flash.access_denied")
        redirect_to admin_root_path
      end

      def set_request
        @order_request = StorefrontOrderRequest.find_by!(token: params[:token])
      end
    end
  end
end
