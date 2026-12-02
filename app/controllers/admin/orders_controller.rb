# frozen_string_literal: true

module Admin
  class OrdersController < BaseController
    include BranchOrderPins

    before_action { require_feature!(:menu) }

    before_action :set_order, only: %i[show receipt void unlock_edit refund change_payment_method]

    # Sortable columns -> the SQL they order by. Whitelisted: the sort key comes from
    # the URL, so it must never reach the query as text. Cashier, customer and item
    # count are subqueries so no join is added next to the eager loads.
    INDEX_SORTS = {
      "order_number" => "(CASE WHEN orders.order_number ~ '^[0-9]+$' THEN orders.order_number::integer END)",
      "created_at"   => "orders.created_at",
      "cashier"      => "(SELECT users.name FROM users WHERE users.id = orders.user_id)",
      "customer"     => "(SELECT COALESCE(customers.name, customers.phone, customers.email) FROM customers WHERE customers.id = orders.customer_id)",
      "order_type"   => "orders.order_type",
      "status"       => "orders.status",
      "items"        => "(SELECT COUNT(*) FROM order_items WHERE order_items.order_id = orders.id)",
      "total"        => "orders.total_cents"
    }.freeze
    INDEX_DEFAULT_SORT = "created_at"
    INDEX_DEFAULT_DIRECTION = "desc"

    def index
      authorize Order

      @focus = params[:focus].presence
      @filter_date = params[:date].presence
      @q = Order.ransack(params[:q])
      scope = @q.result
      scope = scope.on_date(@filter_date) if @filter_date.present?
      scope = apply_focus_filter(scope)
      load_report_filters
      @delivery_summary = delivery_summary(scope) if @q.order_type_eq == "delivery"
      scope = scope.includes(:user, :customer, :payments, :order_items, :delivery_area)
      @sort = INDEX_SORTS.key?(params[:sort].to_s) ? params[:sort].to_s : INDEX_DEFAULT_SORT
      @direction = %w[asc desc].include?(params[:dir].to_s) ? params[:dir].to_s : INDEX_DEFAULT_DIRECTION
      scope = apply_sort(scope)

      @pagy, @orders = pagy(:offset, scope, limit: 50)
      @filtered = @focus.present? || @filter_date.present? || params[:q].present?
      @cashiers = User.where(role: %w[cashier manager owner]).order(:name)
      @customers = Customer.order(Arel.sql("COALESCE(name, phone, email)")).limit(500)
      load_order_stats
    end

    def show
      authorize @order
      @order_items = OrderItem.in_menu_order(@order.order_items.includes(:combo, :order_item_modifiers, :order_discounts, menu_item: :category))
      @payments = @order.payments.includes(:processed_by_user).order(created_at: :desc)
      @order_events = @order.order_events.includes(:user).order(created_at: :desc)
      @refund_vouchers = @order.refund_vouchers.to_a
      if policy(@order).void? && @order.paid_in_closed_drawer?
        @refund_treasuries = refund_treasuries
        @suggested_refund_treasury = @order.suggested_refund_treasury
      end
    end

    # The customer receipt on 80mm paper, printed from the admin's own browser: an
    # order looked into days later is printed where the admin is, not at the
    # branch's printer. The customer's receipt as it is, plus who printed it and when.
    def receipt
      authorize @order, :show?
      @order_items = OrderItem.in_menu_order(@order.order_items.includes(:combo, :order_item_modifiers, :order_discounts, menu_item: :category))
      @payments = @order.payments.where(status: "completed").order(:created_at)
      @void_event = @order.order_events.includes(:user).where(event_type: "void").order(:created_at).last if @order.cancelled?
      render layout: "print_receipt"
    end

    def change_payment_method
      authorize @order, :change_payment_method?

      payment = @order.payments.find(params[:payment_id])
      result = ::Payments::ChangeMethodService.call(payment: payment, new_method: params[:payment_method], user: current_user)

      if result.success?
        redirect_to admin_order_path(@order), notice: t("flash.pos.payment_method_changed")
      else
        redirect_to admin_order_path(@order), alert: helpers.payment_method_change_error(result.error)
      end
    end

    # Owners and managers void straight away; everyone else needs the branch's
    # void-orders PIN. Money a closed drawer took in is refunded by a payment voucher
    # from the treasury picked on the form (Orders::VoidService).
    def void
      authorize @order, :void?
      unless policy(@order).skip_branch_pin?
        if (error = void_pin_error(@order.location))
          return redirect_to admin_order_path(@order), alert: error, status: :see_other
        end
      end

      refund_treasury = refund_treasuries.find_by(id: params[:refund_treasury_id]) if params[:refund_treasury_id].present?
      result = ::Orders::VoidService.call(order: @order, user: current_user, reason: params[:reason],
                                          refund_treasury: refund_treasury)
      unless result.voided?
        alert = result.error == :treasury_required ? t("flash.order.refund_treasury_required") : t("flash.order.cannot_void")
        return redirect_to admin_order_path(@order), alert: alert, status: :see_other
      end

      AuditLogEntry.record!(action: "order.void_with_pin", record: @order, user: current_user) unless policy(@order).skip_branch_pin?
      notice = if result.voucher
                 t("flash.order.voided_and_refunded_by_voucher", amount: helpers.format_money(result.refunded_cents),
                                                                 number: result.voucher.number,
                                                                 treasury: result.voucher.treasury.name)
               elsif result.refunded_cents.positive?
                 t("flash.order.voided_and_refunded", amount: helpers.format_money(result.refunded_cents))
               else
                 t("flash.order.voided")
               end
      redirect_to admin_order_path(@order), notice: notice, status: :see_other
    end

    # Reopens a placed, unpaid order in the register at the order's own branch.
    # Owners and managers skip the branch's edit-orders PIN.
    def unlock_edit
      authorize @order, :unlock_edit?
      unless pos_branch_allowed?(@order.location)
        return redirect_to admin_order_path(@order), alert: t("flash.order.edit_branch_not_allowed"), status: :see_other
      end

      unless @order.editing_placed?
        error = @order.with_lock do
          reason = if policy(@order).skip_branch_pin?
                     t("flash.pos.unlock.not_unlockable") unless @order.unlockable_for_edit?
                   else
                     unlock_error(@order.location)
                   end
          reason.tap { unlock! unless reason }
        end
        return redirect_to admin_order_path(@order), alert: error, status: :see_other if error
      end

      switch_pos_branch!(@order.location)
      session.delete(:pending_order_params)
      session[:current_order_id] = @order.id
      redirect_to pos_path, notice: t("flash.pos.order_unlocked", number: @order.order_number), status: :see_other
    end

    def refund
      authorize @order, :refund?
      amount_cents = (params[:amount_pounds].to_s.tr("٠١٢٣٤٥٦٧٨٩٫", "0123456789.").to_f * 100).round
      if amount_cents <= 0 || amount_cents > @order.refundable_cents
        return redirect_to admin_order_path(@order),
                           alert: t("flash.order.refund_out_of_range", max: helpers.format_money(@order.refundable_cents))
      end

      ::Payments::RefundService.call(order: @order, amount_cents: amount_cents, reason: params[:reason], user: current_user)
      redirect_to admin_order_path(@order), notice: t("flash.order.refunded")
    end

    private

    def set_order
      @order = Order.find(params[:id])
    end

    # Where a void's closed-drawer refund may come from: money treasuries this user
    # may see.
    def refund_treasuries
      Treasury.payable.active.visible_to(current_user).ordered
    end

    def pos_branch_allowed?(location)
      location.present? && (current_user.all_locations? || current_user.location_ids.include?(location.id))
    end

    # The register works in one branch at a time (PosLocationScoped); an order is
    # edited in its own. A till from another branch is dropped so the register asks.
    def switch_pos_branch!(location)
      return if session[:pos_location_id] == location.id

      session[:pos_location_id] = location.id
      cookies.permanent.signed[PosLocationScoped::POS_LOCATION_COOKIE] = location.id
      session.delete(:pos_workstation_id)
    end

    # Empty values go last either way, and ties fall back to newest first so the page
    # order is stable between clicks.
    def apply_sort(scope)
      scope.reorder(
        Arel.sql("#{INDEX_SORTS.fetch(@sort)} #{@direction.upcase} NULLS LAST"),
        Arel.sql("orders.created_at DESC"),
        Arel.sql("orders.id DESC")
      )
    end

    def apply_focus_filter(scope)
      case @focus
      when "open" then scope.open_orders
      when "unpaid" then scope.unpaid
      else scope
      end
    end

    # Filters a report link sets (e.g. the Delivery areas report): a business-date
    # range, the report's statuses, a branch and a delivery area. They have no field
    # on the form, so the page shows them as chips and keeps them as hidden fields.
    REPORT_FILTER_KEYS = %w[business_date_gteq business_date_lteq status_in location_id_eq
                            delivery_area_id_eq delivery_area_id_null].freeze

    def load_report_filters
      q = params[:q].respond_to?(:to_unsafe_h) ? params[:q].to_unsafe_h : {}
      @report_filters = q.slice(*REPORT_FILTER_KEYS).compact_blank
      @report_location = Location.find_by(id: @report_filters["location_id_eq"]) if @report_filters["location_id_eq"]
      @report_area = DeliveryArea.find_by(id: @report_filters["delivery_area_id_eq"]) if @report_filters["delivery_area_id_eq"]
    end

    # The same three numbers the Delivery areas report shows for these orders, so a
    # click from the report lands on a list that adds up to the number clicked.
    def delivery_summary(scope)
      count, fees, food = scope.reorder(nil).pick(
        Arel.sql("COUNT(*)"), Arel.sql("COALESCE(SUM(delivery_fee_cents), 0)"),
        Arel.sql("COALESCE(SUM(COALESCE(subtotal_cents, 0) - COALESCE(discount_cents, 0)), 0)")
      )
      { orders: count.to_i, fee_cents: fees.to_i, food_cents: food.to_i }
    end

    def load_order_stats
      today = BusinessDay.today
      @today_count = Order.on_date(today).count
      # Net of refunds: a refunded order stays "completed" at its full total.
      completed_today = Order.on_date(today).where(status: "completed")
      # Delivery fees are the driver's money, not revenue.
      @today_revenue_cents = completed_today.sum(:total_cents) - completed_today.sum(:delivery_fee_cents) -
                             ::Accounting::RevenueCalculator.refunds_cents(completed_today.pluck(:id))
      @open_count = Order.open_orders.count
      @unpaid_count = Order.unpaid.count
    end
  end
end
