# frozen_string_literal: true

module Accounting
  # Cashier sales for one cash-drawer session: hard cash + shared digital wallets.
  # Prefers payments linked to the session; falls back to order owner + time window.
  #
  # Counts takings from both selling motions. A restaurant's cash arrives as POS
  # payments; a distributor's arrives as customer invoices settled at the counter,
  # which are not orders at all. Leaving those out made the drawer read over by the
  # whole day's invoice cash, every day.
  class SessionSalesSummary
    Result = Struct.new(
      :opening_float_cents,
      :cash_cents,
      :cash_refunds_cents,
      :instapay_cents,
      :vodafone_cash_cents,
      :driver_payout_cents,
      :paid_out_cents,
      keyword_init: true
    ) do
      # Every method figure is already net of refunds (see #sum_for), so the cash
      # figure is the net one. cash_refunds_cents is there to be shown, not subtracted.
      def cash_net_cents
        cash_cents
      end

      def total_sales_cents
        cash_net_cents + instapay_cents + vodafone_cash_cents
      end

      def digital_totals
        {
          "instapay" => instapay_cents,
          "vodafone_cash" => vodafone_cash_cents
        }
      end

      # Delivery fees belong to the driver: kept out of the cash they collected, or
      # handed over from the drawer for an order paid by wallet. Either way they are
      # not in the till. Paid-outs (rent and the like paid from the drawer) left
      # it too, each on its own expense.
      def expected_cash_cents
        opening_float_cents + cash_net_cents - driver_payout_cents.to_i - paid_out_cents.to_i
      end
    end

    def self.for_session(session)
      new(session).call
    end

    def self.for_user_window(user_id:, start_time:, end_time:, opening_float_cents: 0)
      new(nil, user_id: user_id, start_time: start_time, end_time: end_time, opening_float_cents: opening_float_cents).call
    end

    def initialize(session, user_id: nil, start_time: nil, end_time: nil, opening_float_cents: 0)
      @session = session
      @user_id = session&.user_id || user_id
      @start_time = start_time
      @end_time = end_time
      @opening_float_cents = session&.opening_float_cents || opening_float_cents
    end

    def call
      Result.new(
        opening_float_cents: @opening_float_cents.to_i,
        cash_cents: sum_for("cash") + invoice_sales_for("cash"),
        cash_refunds_cents: refunds_for("cash"),
        instapay_cents: sum_for("instapay") + invoice_sales_for("instapay"),
        vodafone_cash_cents: sum_for("vodafone_cash") + invoice_sales_for("vodafone_cash"),
        driver_payout_cents: driver_payout_cents,
        paid_out_cents: @session&.paid_out_cents.to_i
      )
    end

    # The delivery orders whose fee this drawer paid out to the driver (see
    # Order#apply_delivery_fee!). A voided order never went out, so its fee is not
    # a payout: the whole payment is refunded instead.
    def delivery_orders
      scope = Order.where.not(status: "cancelled").where("orders.delivery_fee_cents + orders.delivery_fee_discount_cents > 0")
      if @session
        scope.where(delivery_fee_drawer_session_id: @session.id)
      elsif @user_id.present?
        scope.where(user_id: @user_id, created_at: range_start..range_end)
      else
        Order.none
      end
    end

    # What the totals are made of, for a page that wants to show the rows. Read-only,
    # and built from the same scopes as the figures, so the list always adds up to them.
    #
    # Every status is returned: a payment refunded in full is not in the totals, but
    # a manager reading the drawer needs to see it was taken and given back.
    def payments
      window_scope.includes(:processed_by_user, order: :user).order("payments.created_at")
    end

    # The expenses paid in cash out of this drawer (see Accounting::DrawerPaidOuts).
    def paid_outs
      return Expense.none unless @session

      @session.paid_out_expenses.includes(:expense_category, :user).order(:created_at)
    end

    # Counter sales settled on the invoice itself, which are not payments.
    def invoices
      return CustomerInvoice.none if @user_id.blank?

      CustomerInvoice.confirmed
        .where(payment_method: INVOICE_METHODS, user_id: @user_id)
        .where(confirmed_at: range_start..range_end)
        .includes(:customer)
        .order(:confirmed_at)
    end

    private

    INVOICE_METHODS = %w[cash instapay vodafone_cash].freeze

    def range_start
      @start_time || @session&.created_at
    end

    def range_end
      return @end_time if @end_time
      return Time.current if @session.nil? || @session.status == "open"

      @session.closed_time
    end

    # Money taken and not given back. A refunded payment still counts for whatever
    # part of it the customer kept: leaving partly refunded payments out altogether
    # dropped the kept part from the drawer, and the till then read over by it.
    KEPT_STATUSES = %w[completed partially_refunded refunded].freeze

    def base_scope
      window_scope.where(status: KEPT_STATUSES)
    end

    def window_scope
      scope = Payment.joins(:order)

      if @session
        scope.where(
          "(payments.cash_drawer_session_id = :sid) OR " \
          "(payments.cash_drawer_session_id IS NULL AND orders.user_id = :uid AND payments.created_at BETWEEN :start AND :end)",
          sid: @session.id,
          uid: @user_id,
          start: range_start,
          end: range_end
        )
      else
        scope.where(orders: { user_id: @user_id })
          .where(created_at: range_start..range_end)
      end
    end

    def sum_for(method)
      base_scope.where(payment_method: method)
                .sum(Arel.sql("payments.amount_cents - payments.refunded_amount_cents")).to_i
    end

    # Counter sales settled on the invoice itself, taken by this cashier during the
    # session. They carry no Payment row — the invoice is the payment, less any part
    # the customer's credit paid, which never reached the drawer.
    def invoice_sales_for(method)
      return 0 if @user_id.blank?

      CustomerInvoice.confirmed
        .where(payment_method: method, user_id: @user_id)
        .where(confirmed_at: range_start..range_end)
        .sum(Arel.sql("customer_invoices.total_cents - customer_invoices.customer_credit_cents")).to_i
    end

    # The whole fee, whatever an area's offer let the customer off.
    def driver_payout_cents
      delivery_orders.sum(Arel.sql("orders.delivery_fee_cents + orders.delivery_fee_discount_cents")).to_i
    end

    def refunds_for(method)
      base_scope.where(payment_method: method).sum(:"payments.refunded_amount_cents").to_i
    end
  end
end
