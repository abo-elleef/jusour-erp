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

    # Filters that take several values, sent as q[<name>_in][].
    MULTI_FILTERS = %w[location_id user_id customer_id status order_type source].freeze
    # Customers shipped with the page to browse; typing searches all of them.
    CUSTOMER_OPTIONS_LIMIT = 100

    def index
      authorize Order

      normalize_multi_filters
      load_report_filters
      load_filter_date
      @q = Order.ransack(params[:q])
      scope = @q.result
      scope = scope.merge(@filter_date == BusinessDay.today ? Order.on_current_business_day : Order.on_date(@filter_date)) if @filter_date
      @delivery_summary = delivery_summary(scope) if @multi_filters["order_type"] == %w[delivery]
      scope = scope.includes(:user, :customer, :payments, :order_items, :delivery_area)
      @sort = INDEX_SORTS.key?(params[:sort].to_s) ? params[:sort].to_s : INDEX_DEFAULT_SORT
      @direction = %w[asc desc].include?(params[:dir].to_s) ? params[:dir].to_s : INDEX_DEFAULT_DIRECTION
      scope = apply_sort(scope)

      @pagy, @orders = pagy(:offset, scope, limit: 50)
      @filtered = @filter_date.present? || params[:q].present?
      load_filter_options
    end

    # Any customer by name, phone or old code, for the customer filter's search.
    def customer_search
      authorize Order, :index?
      render json: customer_options(::Accounting::PartyOptions.customers_matching(params[:q]))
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

    # Everyone, owners and managers included, needs the branch's void-orders PIN. Money a closed drawer took in is refunded by a payment voucher
    # from the treasury picked on the form (Orders::VoidService).
    def void
      authorize @order, :void?
      if (error = void_pin_error(@order.location))
        return redirect_to admin_order_path(@order), alert: error, status: :see_other
      end

      refund_treasury = refund_treasuries.find_by(id: params[:refund_treasury_id]) if params[:refund_treasury_id].present?
      result = ::Orders::VoidService.call(order: @order, user: current_user, reason: params[:reason],
                                          refund_treasury: refund_treasury,
                                          food_wasted: params[:food_wasted] == "1")
      unless result.voided?
        alert = result.error == :treasury_required ? t("flash.order.refund_treasury_required") : t("flash.order.cannot_void")
        return redirect_to admin_order_path(@order), alert: alert, status: :see_other
      end

      AuditLogEntry.record!(action: "order.void_with_pin", record: @order, user: current_user)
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
    # Everyone needs the branch's edit-orders PIN (unless the branch reopens
    # add-only without it).
    def unlock_edit
      authorize @order, :unlock_edit?
      unless pos_branch_allowed?(@order.location)
        return redirect_to admin_order_path(@order), alert: t("flash.order.edit_branch_not_allowed"), status: :see_other
      end

      unless @order.editing_placed?
        error = @order.with_lock do
          reason = unlock_error(@order.location)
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

    # No date in the URL means today, each branch on its own business day. An empty
    # one (date=) means every day, and so does a report link's own date range.
    def load_filter_date
      ranged = @report_filters.keys.intersect?(%w[business_date_gteq business_date_lteq])
      return if params.key?(:date) ? params[:date].blank? : ranged

      @filter_date = Date.iso8601(params[:date].to_s)
    rescue Date::Error
      @filter_date = BusinessDay.today
    end

    # Folds a single-value filter (q[status_eq]=x: report links, old bookmarks) into
    # its several-values form, so the query, the form and every link built from
    # params read one key. The single value wins when a URL carries both.
    def normalize_multi_filters
      q = params[:q].respond_to?(:to_unsafe_h) ? params[:q].to_unsafe_h : {}
      @multi_filters = MULTI_FILTERS.index_with do |name|
        single = q.delete("#{name}_eq").presence
        many = q.delete("#{name}_in")
        Array(single || many).grep(String).compact_blank.uniq
      end
      @multi_filters.each { |name, values| q["#{name}_in"] = values if values.any? }
      params[:q] = q.compact_blank
    end

    # A picked value always stays in its list, even when the list itself would not
    # hold it: otherwise applying the form again would silently drop it.
    def load_filter_options
      @locations = Location.branches.or(Location.where(id: @multi_filters["location_id"])).ordered
      @cashiers = User.where(role: %w[cashier manager owner])
                      .or(User.where(id: @multi_filters["user_id"])).order(:name)
      picked = Customer.where(id: @multi_filters["customer_id"]).to_a
      browse = Customer.order(Arel.sql("COALESCE(name, phone, email)")).limit(CUSTOMER_OPTIONS_LIMIT).to_a
      @customer_options = customer_options(picked | browse)
    end

    def customer_options(customers)
      customers.map do |customer|
        { value: customer.id, label: customer.display_name,
          keywords: [customer.phone, customer.phone_secondary, customer.legacy_code].compact_blank.join(" ") }
      end
    end

    # Filters a report link sets (e.g. the Delivery areas report): a business-date
    # range and a delivery area. They have no field
    # on the form, so the page shows them as chips and keeps them as hidden fields.
    REPORT_FILTER_KEYS = %w[business_date_gteq business_date_lteq delivery_area_id_eq delivery_area_id_null].freeze

    def load_report_filters
      q = params[:q].respond_to?(:to_unsafe_h) ? params[:q].to_unsafe_h : {}
      @report_filters = q.slice(*REPORT_FILTER_KEYS).compact_blank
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
  end
end
