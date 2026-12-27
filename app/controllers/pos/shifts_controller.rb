# frozen_string_literal: true

module Pos
  class ShiftsController < ApplicationController
    include PosLocationScoped

    layout "pos"

    # The payment-method column shows completed payments only; the filter matches it.
    SHIFT_PAYMENT_STATUS = "completed"

    # Sortable columns of the orders table → SQL columns (fixed strings, never user input).
    # Order numbers are digit strings, so length first makes "10" come after "9".
    # Empty values (no customer, not an offline order) always sort last.
    SHIFT_ORDER_SORTS = {
      "number" => %w[LENGTH(orders.order_number) orders.order_number],
      "offline" => %w[LENGTH(orders.offline_number) orders.offline_number],
      "time" => %w[orders.created_at],
      "type" => %w[orders.order_type],
      "status" => %w[orders.status],
      "customer" => %w[customers.name],
      "payment" => ["(SELECT MIN(sort_payments.payment_method) FROM payments sort_payments " \
                    "WHERE sort_payments.order_id = orders.id AND sort_payments.status = 'completed')"],
      "delivery_fee" => %w[orders.delivery_fee_cents],
      "total" => %w[orders.total_cents]
    }.freeze

    # Arabic-Indic and Persian digits typed into the search box, as ASCII.
    SEARCH_DIGITS = ["٠١٢٣٤٥٦٧٨٩۰۱۲۳۴۵۶۷۸۹", "01234567890123456789"].freeze

    before_action :require_pos_access!
    before_action :set_open_session, only: %i[count reconcile]
    # Both of these end the shift, and neither may happen over an order that was
    # never finished. Checked on the writes rather than on `count`, so a cashier can
    # still see what the drawer should hold while they clear the backlog.
    before_action :block_open_orders!, only: %i[reconcile clock_out]

    def show
      @open_session = current_user.open_cash_drawer_session(location: @pos_location)
      @tab = params[:tab].presence_in(%w[shift orders]) || (@open_session ? "orders" : "shift")
      @today_session = current_user.todays_cash_drawer_session(location: @pos_location)
      @assigned_treasury = current_user.assigned_treasury
      @business_day = BusinessDay.today(location: @pos_location)
      unpaid_orders = unpaid_orders_for(current_user)
      @unpaid_orders_count = unpaid_orders.size
      @unpaid_orders_due_cents = unpaid_orders.sum(&:amount_due_cents)
      @unfinalized_orders_count = unfinalized_orders_for(current_user).count
      @has_draft_cart = draft_order_for(current_user).present?
      drawer = @open_session || @today_session
      @hide_totals = @tab == "orders" ? drawer&.blind_close_for?(current_user) : drawer&.figures_hidden_from?(current_user)
      if @today_session && !@hide_totals
        @today_sales_summary = ::Accounting::SessionSalesSummary.for_session(@today_session)
      end
      load_paid_outs if @open_session && @tab == "shift"
      load_shift_orders if @tab == "orders"
    end

    def open_drawer
      authorize CashDrawerSession, :open_drawer?

      if @pos_location.blank?
        return redirect_to pos_shift_path, alert: t("flash.pos.shift.select_branch_first")
      end

      if current_user.open_cash_drawer_session(location: @pos_location)
        return redirect_to pos_shift_path, alert: t("flash.pos.shift.drawer_already_open")
      end

      treasury = current_user.assigned_treasury
      unless treasury&.active? && treasury.treasury_type == "cash_drawer"
        return redirect_to pos_shift_path, alert: t("flash.pos.shift.no_assigned_treasury")
      end

      session = CashDrawerSession.create!(
        user: current_user,
        treasury: treasury,
        location: @pos_location,
        session_date: BusinessDay.today(location: @pos_location),
        opening_float_cents: (params[:opening_float].to_f * 100).to_i,
        float_source_treasury: Treasury.float_source,
        status: "open"
      )
      ::Accounting::CashReconciliationService.new(session).compute_expected!
      ::Accounting::TreasuryLedgerService.sync_drawer_open!(session)
      redirect_to pos_shift_path, notice: t("flash.accounting.drawer_opened")
    rescue ActiveRecord::RecordInvalid => e
      redirect_to pos_shift_path, alert: e.record.errors.full_messages.to_sentence
    end

    def clock_in
      authorize ShiftLog, :clock_in?
      if current_user.clocked_in?
        return redirect_to pos_shift_path, alert: t("flash.accounting.already_clocked_in")
      end

      shift = ShiftLog.create!(
        user: current_user,
        clocked_in_at: Time.current,
        hourly_rate_cents: current_user.hourly_rate_cents,
        status: "active"
      )
      AuditLogEntry.record!(action: "shift.clock_in", record: shift, user: current_user)
      redirect_to pos_shift_path, notice: t("flash.accounting.clocked_in", time: l(Time.current, format: :short_time))
    end

    def count
      authorize @open_session, :count?
      service = ::Accounting::CashReconciliationService.new(@open_session)
      service.compute_expected!
      @blind_close = @open_session.figures_hidden_from?(current_user)
      @sales_summary = service.sales_summary unless @blind_close
      load_paid_outs
      load_deposit_destination
    end

    def reconcile
      authorize @open_session, :reconcile?

      counted_cents = (params[:counted_cash].to_f * 100).to_i

      assign_deposit_treasury!

      service = ::Accounting::CashReconciliationService.new(@open_session)
      service.compute_expected!
      expected = service.sales_summary.cash_in_hand_cents

      # An empty count is only believable when the drawer should be empty too (no
      # float, no cash sales). Otherwise it is almost certainly a form left blank.
      if counted_cents <= 0 && expected.positive?
        return redirect_to count_pos_shift_path, alert: t("flash.pos.shift.count_required")
      end

      # A large over/short never blocks the close: the service alerts owners and
      # managers when it passes the branch's limit.
      service.recount!(counted_cents, by: current_user)
      discard_empty_drafts!

      # The slip the cashier and the shift manager sign. Never blocks closing.
      Printing::PrintDrawerCloseService.call(session: @open_session.reload, workstation: @pos_workstation)

      deposit = @open_session.reload.deposit_treasury
      notice = if deposit
        t("flash.accounting.drawer_banked_to_treasury", treasury: deposit.name)
      else
        t("flash.accounting.drawer_reconciled_to_treasury", treasury: @open_session.treasury.name)
      end
      redirect_to pos_shift_path, notice: notice
    end

    # Reprint the closing slip of a drawer that has been counted. The cashier's own,
    # or any when an admin asks.
    def print_closing_slip
      drawer = CashDrawerSession.find(params[:session_id])
      authorize drawer, :print_slip?

      Printing::PrintDrawerCloseService.call(session: drawer, workstation: @pos_workstation)
      redirect_to pos_shift_path, notice: t("flash.pos.shift.closing_slip_queued")
    rescue Pundit::NotAuthorizedError
      redirect_to pos_shift_path, alert: t("flash.pos.shift.closing_slip_unavailable")
    end

    def clock_out
      shift = current_user.current_shift
      unless shift
        return redirect_to pos_shift_path, alert: t("flash.pos.shift.not_clocked_in")
      end

      authorize shift, :clock_out?
      ::Accounting::ClockOutService.new(shift, user: current_user).call
      redirect_to pos_shift_path, notice: t("flash.accounting.clocked_out")
    rescue Accounting::ClockOutService::Error => e
      redirect_to pos_shift_path, alert: e.message
    end

    private

    def require_pos_access!
      return if current_user&.can_access_pos?

      flash[:alert] = t("flash.pos_access")
      redirect_to root_path
    end

    def set_open_session
      @open_session = current_user.open_cash_drawer_session(location: @pos_location)
      return if @open_session

      redirect_to pos_shift_path, alert: t("flash.pos.shift.no_open_drawer")
    end

    # Cash paid out of the open drawer this shift (Accounting::DrawerPaidOuts).
    def load_paid_outs
      @paid_outs = @open_session.paid_out_expenses.includes(:expense_category, :user).order(:created_at).to_a
      @paid_out_categories = ::Accounting::DrawerPaidOuts.categories
    end

    # The branch decides where its takings go, not whoever happens to be closing.
    # The cashier is shown the destination; they do not choose it.
    def load_deposit_destination
      location = @open_session.location
      @deposit_treasury = location&.deposit_treasury_or_default
      @deposit_is_fallback = @deposit_treasury.present? && !location&.deposit_treasury_configured?
    end

    def assign_deposit_treasury!
      load_deposit_destination
      @open_session.update!(deposit_treasury: @deposit_treasury)
    end

    # An order is done with when it is finished and paid. Unfinished ones go to
    # the shift's orders tab; finished-but-unpaid ones to Collect Payment, which
    # lists only this cashier's orders — nobody else will collect them.
    def block_open_orders!
      count = unfinalized_orders_for(current_user).count
      if count.positive?
        return redirect_to pos_shift_path(tab: "orders"),
                           alert: t("flash.pos.shift.finish_orders_first", count: count)
      end

      unpaid = current_user.unpaid_shift_orders(location: @pos_location).size
      return if unpaid.zero?

      redirect_to pos_orders_path, alert: t("flash.pos.shift.collect_payment_first", count: unpaid)
    end

    # Closing the drawer ends the shift: any cart this cashier saved at this branch
    # and never put an item in is deleted, so nothing empty outlives the shift.
    def discard_empty_drafts!
      Order.empty_drafts.where(user_id: current_user.id, location_id: @pos_location&.id).find_each do |order|
        Orders::DiscardEmptyDraftService.call(order, user: current_user)
      end
      session.delete(:current_order_id) unless Order.exists?(id: session[:current_order_id])
    end

    def unfinalized_orders_for(user)
      user.unfinalized_shift_orders(location: @pos_location)
    end

    def unpaid_orders_for(user)
      # Same definition as Collect Payment, so the shift warning and the screen it
      # sends the cashier to can never disagree about what is still owed.
      Order.not_fully_paid
        .where(user: user)
        .includes(:payments)
        .limit(100)
        .select { |order| order.amount_due_cents.positive? }
    end

    def draft_order_for(user)
      return unless session[:current_order_id]

      Order.find_by(id: session[:current_order_id], status: "draft", user_id: user.id)
    end

    def load_shift_orders
      # The cashier sees their current drawer session and nothing older: no order
      # is rung without an open drawer, so the session is the shift. Orders left
      # open from an earlier session are the admin's to handle, not the cashier's.
      @shift_drawer = current_user.current_drawer_session(location: @pos_location)
      unfinalized = unfinalized_orders_for(current_user)
      @open_orders_count = unfinalized.count
      @paid_open_orders_count = unfinalized.includes(:payments).count(&:fully_paid?)

      session_orders = @shift_drawer ? @shift_drawer.orders.without_empty_drafts : Order.none
      @shift_time_range = @shift_drawer && [@shift_drawer.order_window.begin, @shift_drawer.order_window.end]

      # One list, two views: "open" is what the cashier came here to clear and is
      # the default whenever anything is open; "all" is the session's history.
      @filter = params[:filter].presence_in(%w[open all]) || (@open_orders_count.positive? ? "open" : "all")
      shown = Order.where(id: (@filter == "open" ? unfinalized : session_orders).select(:id))

      # Methods actually taken in this list, so the dropdown never offers an empty choice.
      @payment_method_options = Payment.where(order_id: shown.select(:id), status: SHIFT_PAYMENT_STATUS)
        .distinct.pluck(:payment_method)
        .sort_by { |method| Payment::METHODS.index(method) || Payment::METHODS.size }

      @order_type_filter = params[:order_type].presence_in(Order::ORDER_TYPES)
      @payment_method_filter = params[:payment_method].presence_in(Payment::METHODS)
      shown = shown.where(order_type: @order_type_filter) if @order_type_filter
      if @payment_method_filter
        shown = shown.where(id: Payment.where(payment_method: @payment_method_filter, status: SHIFT_PAYMENT_STATUS)
                                       .select(:order_id))
      end

      @query = params[:q].to_s.strip.tr(*SEARCH_DIGITS).first(100)
      shown = shown.where(id: shift_order_search(@query).select(:id)) if @query.present?

      @sort = params[:sort].presence_in(SHIFT_ORDER_SORTS.keys) || "time"
      @direction = params[:dir] == "asc" ? "asc" : "desc"
      sorted = @sort == "customer" ? shown.left_joins(:customer) : shown
      @shift_orders = sorted.includes(:customer, :payments)
        .order(Arel.sql(SHIFT_ORDER_SORTS.fetch(@sort).map { |column| "#{column} #{@direction} NULLS LAST" }.join(", ")))
        .order(created_at: :desc)
      @all_orders_count = session_orders.count
      # Filtered to cash, the total row is the drawer's cash takings, so a blind
      # close goes without it. Each order still shows its own amount.
      return if @hide_totals

      # A cancelled order earned nothing, so it is listed but not added up.
      filtered_live = shown.where.not(status: "cancelled")
      @shift_orders_total_cents = filtered_live.sum(:total_cents)
      @shift_orders_total_count = filtered_live.count
      @shift_orders_delivery_fee_cents = filtered_live.sum(:delivery_fee_cents)
    end

    # One box, many fields: order number or table number (exact, a leading # is
    # fine), the offline register's number, the customer's name, phones or email,
    # the order's notes or delivery address, or an item / combo name on it.
    def shift_order_search(query)
      like = "%#{Order.sanitize_sql_like(query)}%"
      exact = query.delete_prefix("#")
      Order.left_joins(:customer).where(<<~SQL.squish, exact: exact, like: like)
        orders.order_number = :exact OR orders.table_number = :exact
        OR orders.offline_number ILIKE :like
        OR customers.name ILIKE :like OR customers.phone ILIKE :like
        OR customers.phone_secondary ILIKE :like OR customers.email ILIKE :like
        OR orders.notes ILIKE :like OR orders.delivery_address ILIKE :like
        OR EXISTS (
          SELECT 1 FROM order_items search_items
          LEFT JOIN menu_items search_menu ON search_menu.id = search_items.menu_item_id
          LEFT JOIN combos search_combos ON search_combos.id = search_items.combo_id
          WHERE search_items.order_id = orders.id
            AND (search_menu.name ILIKE :like OR search_combos.name ILIKE :like)
        )
      SQL
    end

    # Keeps the search, the order-type / payment-method filters and the sort when switching Open ↔ All.
    def shift_orders_filter_params
      { q: @query.presence, order_type: @order_type_filter, payment_method: @payment_method_filter,
        sort: params[:sort].presence && @sort, dir: params[:dir].presence && @direction }.compact
    end
    helper_method :shift_orders_filter_params
  end
end
