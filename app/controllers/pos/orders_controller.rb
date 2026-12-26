# frozen_string_literal: true

module Pos
  class OrdersController < ApplicationController
    include PosLocationScoped

    layout "pos"

    include BranchOrderPins
    include AbandonedCartCleanup

    before_action :require_pos_access!

    def index
      authorize Order, :index_for_payment?

      @filter_type = params[:order_type].presence
      @filter_type = nil if @filter_type == "all"

      @orders = outstanding_orders
      @shift_orders = shift_outstanding_orders
      @shift_drafts = shift_drafts
    end

    # Settles, in cash, in one press, the listed orders from the current shift —
    # the user's own orders, of the chosen type, rung up while this drawer has been
    # open. Older orders stay on the list to be collected one at a time: their cash
    # did not come in through this drawer.
    def collect_all_cash
      authorize Order, :collect_all_cash?

      unless current_user.open_cash_drawer_session(location: @pos_location)
        return redirect_to pos_orders_path(order_type: @filter_type),
                           alert: t("flash.pos.shift.no_open_drawer")
      end

      # Like closing the shift: no sweep while a draft is left. A cashier who taps
      # the button without reading would otherwise take the drafts as counted and
      # find the drawer short. The page shows them in the button's place.
      drafts = shift_drafts.size
      if drafts.positive?
        return redirect_to pos_orders_path(order_type: @filter_type),
                           alert: t("flash.pos.collect_drafts_first", count: drafts)
      end

      result = Payments::BulkCashCollectService.call(orders: shift_outstanding_orders, user: current_user)

      # Delivery orders with no area (where the branch makes it compulsory) are
      # left for the cashier to open and pick the area.
      # So are pickup / dine-in orders still waiting for their customer (or a skip).
      missing = [
        (t("flash.pos.collect_missing_area", count: result.missing_area.size) if result.missing_area.any?),
        (t("flash.pos.collect_missing_customer", count: result.missing_customer.size) if result.missing_customer.any?)
      ].compact
      left_out = missing.join(" ").presence
      if result.any?
        redirect_to pos_orders_path(order_type: @filter_type),
                    notice: t("flash.pos.cash_collected",
                              count: result.settled.size,
                              amount: helpers.format_money(result.collected_cents)),
                    **(left_out ? { alert: left_out } : {})
      else
        redirect_to pos_orders_path(order_type: @filter_type),
                    alert: left_out || t("flash.pos.nothing_to_collect")
      end
    end

    def sync_offline
      authorize Order, :create?
      payload = params.require(:order).permit(
        :order_id, :tip_cents,
        payments_attributes: %i[payment_method amount_cents]
      )
      result = Orders::SyncOfflineService.call(user: current_user, payload: payload.to_h)

      if result.success?
        render json: {
          success: true,
          order_number: result.order.order_number,
          order_id: result.order.id
        }, status: :created
      else
        render json: { success: false, errors: result.errors }, status: :unprocessable_entity
      end
    end

    def show
      @order = Order.includes(:payments, order_items: [:menu_item, :combo, :order_item_modifiers])
                    .find(params[:id])
      @order.recalculate_totals!
      authorize @order, :show?

      @from_shift = params[:from] == "shift"
      @order_items = OrderItem.in_menu_order(@order.order_items.includes(:combo, :order_item_modifiers, :order_discounts, menu_item: :category))
      @payments = @order.payments.order(created_at: :desc)

      # A voided order has nothing to collect: without this, voiding an unpaid order
      # from its own page bounced the cashier off it with "not authorized".
      if @from_shift || @order.cancelled? || @order.amount_due_cents.zero?
        return
      end

      authorize @order, :checkout?
      session[:checkout_order_id] = @order.id
    end

    def resume
      order = Order.find(params[:id])
      authorize order, :show?
      unless order.draft? && order.user == current_user
        authorize order, :resume_table?
      end

      discard_abandoned_cart!(keep_id: order.id)
      session[:current_order_id] = order.id
      redirect_to pos_path, notice: t("flash.pos.order_resumed")
    end

    # Reopens a placed, unpaid order in the register for changes, after the branch's
    # edit-orders PIN. An order already unlocked just goes back to the register: the
    # PIN was typed once, and the order stays open until it is placed again.
    def unlock_edit
      @order = Order.find(params[:id])
      authorize @order, :unlock_edit?

      unless @order.editing_placed?
        error = @order.with_lock do
          unlock_error(@order.location).tap { |reason| unlock! unless reason }
        end
        # Back to wherever the PIN was typed: the order page, or the orders list
        # (with its filters) when unlocking straight from a row.
        if error
          return redirect_back_or_to pos_order_path(@order, from: params[:from]), alert: error, status: :see_other
        end
      end

      discard_abandoned_cart!(keep_id: @order.id)
      session.delete(:pending_order_params)
      session[:current_order_id] = @order.id
      redirect_to pos_path, notice: t("flash.pos.order_unlocked", number: @order.order_number), status: :see_other
    end

    # Links a customer to an order that has none, from the order page — after it
    # was placed or paid, until the drawer that took its money closes
    # (Order#customer_linkable?). Same phone popup as the cart, Skip included.
    def link_customer
      @order = Order.find(params[:id])
      authorize @order, :link_customer?

      # Skip, from the payment side's gate (Order#needs_customer_before_payment?).
      if params[:skip].present?
        @order.update!(customer_skip_reason: "skipped") if @order.customer_skippable?
        return redirect_to pos_order_path(@order, from: params[:from]), status: :see_other
      end

      result = ::Orders::LinkCustomerService.call(order: @order, customer_id: params[:customer_id],
                                                  phone: params[:phone], name: params[:name])
      message = result.success? ? { notice: t("flash.pos.customer_linked", name: result.customer.display_name) } : { alert: result.error }
      redirect_to pos_order_path(@order, from: params[:from]), status: :see_other, **message
    end

    # Voids a placed order from the register after the branch's void-orders PIN
    # (six digits, separate from the edit PIN). Same effect as the admin void:
    # cancelled, stock and loyalty put back, anything paid refunded.
    def void
      @order = Order.find(params[:id])
      if policy(@order).void_needs_admin?
        return redirect_to pos_order_path(@order, from: params[:from]),
                           alert: t("flash.pos.void.drawer_closed"), status: :see_other
      end
      authorize @order, :void_with_pin?

      error = void_pin_error(@order.location)
      if error
        return redirect_back_or_to pos_order_path(@order, from: params[:from]), alert: error, status: :see_other
      end

      reason = params[:reason].to_s.strip.presence || t("pos.orders.void_default_reason")
      result = ::Orders::VoidService.call(order: @order, user: current_user, reason: reason, open_drawers_only: true,
                                          food_wasted: params[:food_wasted] == "1")
      unless result.voided?
        alert = result.error == :drawer_closed ? t("flash.pos.void.drawer_closed") : t("flash.order.cannot_void")
        return redirect_to pos_order_path(@order, from: params[:from]), alert: alert, status: :see_other
      end

      AuditLogEntry.record!(action: "order.void_with_pin", record: @order, user: current_user)
      session.delete(:current_order_id) if session[:current_order_id] == @order.id
      notice = if result.refunded_cents.positive?
                 t("flash.order.voided_and_refunded", amount: helpers.format_money(result.refunded_cents))
               else
                 t("flash.order.voided")
               end
      redirect_to pos_order_path(@order, from: params[:from]), notice: notice, status: :see_other
    end

    # The cashier's discount, from the register or the order page: a percentage
    # or an amount off the order, with the branch's discount PIN above the
    # company's limit.
    def apply_discount
      @order = Order.find(params[:id])
      authorize @order, :apply_discount?
      ::Discounts::CashierDiscountService.apply(
        order: @order, user: current_user,
        discount_type: params[:discount_type], value: params[:value], reason: params[:reason],
        pin: params[:pin]
      )
      redirect_back_or_to pos_order_path(@order), notice: t("flash.pos.discount_applied"), status: :see_other
    rescue ::Discounts::CashierDiscountService::Error => e
      redirect_back_or_to pos_order_path(@order), alert: e.message, status: :see_other
    end

    def remove_discount
      @order = Order.find(params[:id])
      authorize @order, :apply_discount?
      ::Discounts::CashierDiscountService.remove(order: @order, user: current_user)
      redirect_back_or_to pos_order_path(@order), notice: t("flash.pos.discount_removed"), status: :see_other
    rescue ::Discounts::CashierDiscountService::Error => e
      redirect_back_or_to pos_order_path(@order), alert: e.message, status: :see_other
    end

    def update_fulfillment
      @order = Order.find(params[:id])
      authorize @order, :update?
      raise Pundit::NotAuthorizedError if @order.cancelled?

      attrs = params.permit(:order_type, :table_number, :delivery_address).to_h
      attrs[:delivery_address] = nil if @order.customer.blank?

      if @order.update(attrs)
        if @order.delivery? && @order.customer.present? && @order.delivery_address.blank?
          addr = @order.customer.default_address
          @order.update!(delivery_address: addr.address) if addr.present?
        end
        redirect_to pos_order_path(@order, from: params[:from]),
                    notice: t("flash.pos.order_updated")
      else
        redirect_to pos_order_path(@order, from: params[:from]),
                    alert: @order.errors.full_messages.to_sentence
      end
    end

    # Saves the delivery fee without taking a payment, so an order that goes out
    # before it is paid shows what the driver should bring back. The payment modal
    # sends it from the POS screen (answered with a Turbo Stream that re-renders the
    # cart and the modal) or from an order's checkout page (answered with a redirect).
    def delivery_fee
      @order = Order.find(params[:id])
      authorize @order, @order.draft? ? :update? : :record_payment?

      # The area can be picked here too, even once the fee is locked by a part
      # payment: it is only a record of where the order went.
      alert = save_picked_delivery_area(@order)
      # Absent when the modal only sent the area (fee already locked).
      unless alert || params[:delivery_fee_pounds].nil?
        cents = Order.delivery_fee_cents_from(params[:delivery_fee_pounds].to_s)
        alert = if cents.negative?
                  t("flash.pos.negative_delivery_fee")
                elsif !@order.apply_delivery_fee!(cents)
                  t("flash.pos.delivery_fee_locked")
                end
      end

      if params[:checkout].present? || alert
        redirect_back fallback_location: pos_order_path(@order, from: params[:from]),
                      **(alert ? { alert: alert } : { notice: t("flash.pos.delivery_fee_saved") })
      else
        respond_to do |format|
          format.turbo_stream
          format.html { redirect_to pos_path, notice: t("flash.pos.delivery_fee_saved") }
        end
      end
    end

    # A customer who paid one way and wants to pay another (cash → InstaPay, say),
    # while the drawer that took the payment is still open.
    def change_payment_method
      @order = Order.find(params[:id])
      authorize @order, :change_payment_method?

      payment = @order.payments.find(params[:payment_id])
      result = Payments::ChangeMethodService.call(payment: payment, new_method: params[:payment_method], user: current_user)

      if result.success?
        redirect_to pos_order_path(@order, from: params[:from]), notice: t("flash.pos.payment_method_changed")
      else
        redirect_to pos_order_path(@order, from: params[:from]), alert: helpers.payment_method_change_error(result.error)
      end
    end

    def complete
      @order = Order.find(params[:id])
      authorize @order, :complete?

      if Orders::CompleteService.call(@order, user: current_user)
        # Clearing a table from the board goes back to the board; a row on My Shift
        # goes back to the same list.
        destination = if params[:from] == "tables" then pos_tables_path
                      elsif shift_return_path then shift_return_path
                      else pos_order_path(@order, from: params[:from])
                      end
        redirect_to destination, notice: t("flash.pos.order_completed")
      else
        redirect_to shift_return_path || pos_order_path(@order, from: params[:from]), alert: t("flash.pos.order_not_completable")
      end
    end

    # The driver took the order, then handed it over. Two times on a delivery order
    # and nothing else: its status, payment and the shift close are untouched.
    def mark_delivery
      @order = Order.find(params[:id])
      authorize @order, :mark_delivery?

      stage = params[:stage].to_s
      marked = @order.mark_delivery_stage!(stage, by: current_user)
      message = marked ? { notice: t("flash.pos.delivery_marked.#{stage}") } : { alert: t("flash.pos.delivery_not_marked") }
      redirect_to shift_return_path || pos_order_path(@order, from: params[:from]), **message
    end

    # End of shift: complete this cashier's open orders whose payment is already
    # fully collected. Scoped to their own orders — a cashier closing down must not
    # sweep the next register's tickets off the pass. Unpaid or part-paid ones stay
    # open for Collect Payment. (There is no "complete all regardless of payment":
    # it was removed 2026-11-18 because cashiers pressed it by mistake.)
    def complete_paid
      authorize Order, :complete_all?
      complete_and_redirect(open_orders_for(current_user).includes(:payments).select(&:fully_paid?))
    end

    def complete_and_redirect(orders)
      result = Orders::CompleteService.call_all(orders, user: current_user)

      # Three outcomes, not two. "Nothing was completed" and "there was nothing to
      # complete" are different things, and telling a cashier the second when the
      # first is true sends them looking for orders the page says do not exist.
      if result.completed.any?
        redirect_to pos_shift_path(tab: "orders"), flash: {
          notice: t("flash.pos.orders_completed", count: result.completed.size),
          alert: (t("flash.pos.orders_not_completable", count: result.skipped.size) if result.skipped.any?)
        }.compact
      elsif result.skipped.any?
        redirect_to pos_shift_path(tab: "orders"),
                    alert: t("flash.pos.orders_not_completable", count: result.skipped.size)
      else
        redirect_to pos_shift_path(tab: "orders"), alert: t("flash.pos.no_orders_to_complete")
      end
    end
    private :complete_and_redirect

    def destroy
      @order = Order.find(params[:id])
      authorize @order, :destroy?

      number = @order.display_number
      order_id = @order.id
      AuditLogEntry.record!(action: "order.discard", record: @order, user: current_user)
      @order.destroy!
      session.delete(:current_order_id) if session[:current_order_id] == order_id

      destination = params[:from] == "collect" ? pos_orders_path : pos_shift_path(tab: "orders")
      redirect_to destination, notice: t("flash.pos.order_discarded", number: number)
    end

    def print_receipt
      @order = Order.find(params[:id])
      authorize @order, :show?
      Printing::PrintReceiptService.call(order: @order, manual: true)
      # From the register itself, stay on the register: the cart is still being built.
      destination = params[:from] == "pos" ? pos_path : pos_order_path(@order, from: params[:from])
      redirect_to destination, notice: t("flash.pos.print_queued")
    end

    private

    # Saves the delivery area sent with the payment modal's fee form. Returns an
    # error message, or nil when nothing was sent or it saved.
    def save_picked_delivery_area(order)
      area_id = params[:delivery_area_id].presence
      return nil if area_id.nil? || !order.delivery?
      return nil if order.update(delivery_area_id: area_id)

      message = order.errors.full_messages.to_sentence
      order.restore_attributes
      message
    end

    def outstanding_orders
      @filter_type ||= begin
        t = params[:order_type].presence
        t == "all" ? nil : t
      end
      @q ||= Order.ransack(params[:q])
      scope = @q.result.not_fully_paid.includes(:customer, :user, :payments)
      scope = scope.where(order_type: @filter_type) if @filter_type.present?
      # A cashier collects only on their own orders, and must before closing the
      # shift (Pos::ShiftsController#block_open_orders!), so nobody needs anyone
      # else's here.
      scope = scope.where(user: current_user)
      scope.limit(100).to_a.select { |order| order.amount_due_cents.positive? }
    end

    # The listed orders that belong to the open drawer session. Same definition of
    # "this shift" as the close guard (CashDrawerSession#orders), so a sweep clears
    # exactly what would otherwise stop the drawer from closing.
    def shift_outstanding_orders
      drawer = current_user.open_cash_drawer_session(location: @pos_location)
      return [] unless drawer

      shift_ids = drawer.orders.pluck(:id).to_set
      # Never a draft: a cart nobody placed is often one the register lost track of
      # (the cashier rang the same food up again in a new order), so sweeping it in
      # cash books money that never came in and leaves the drawer short. A draft
      # still stops the shift closing; the cashier resumes it and charges it, or
      # deletes it.
      outstanding_orders.select { |order| shift_ids.include?(order.id) && !order.draft? }
    end

    # This cashier's drafts with items in the open drawer session, of every order
    # type whatever the filter: any one of them stops Collect all cash, as it stops
    # the shift closing.
    def shift_drafts
      drawer = current_user.open_cash_drawer_session(location: @pos_location)
      return [] unless drawer

      drawer.unfinished_orders.where(status: "draft").includes(:order_items).to_a
    end

    # The My Shift list a row's Complete came from, if it is one (never an
    # arbitrary URL: this goes straight into a redirect).
    def shift_return_path
      path = params[:return_to].to_s
      return unless params[:from] == "shift"
      return unless path == pos_shift_path || path.start_with?("#{pos_shift_path}?")

      path
    end

    def open_orders_for(user)
      user.unfinalized_shift_orders(location: @pos_location).includes(:order_items)
    end

    def require_pos_access!
      return if current_user&.can_access_pos?

      flash[:alert] = t("flash.pos_access")
      redirect_to root_path
    end
  end
end
