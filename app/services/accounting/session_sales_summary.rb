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
      :returned_cents,
      :returned_from_drawer_cents,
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

      # The cash someone counting now should find: the expected cash, less what was
      # refunded out of it for orders returned after the close. The drawer itself
      # keeps the figures it was closed on (CashReconciliationService#recount!).
      def cash_in_hand_cents
        expected_cash_cents - returned_from_drawer_cents.to_i
      end
    end

    # An order voided after this drawer was closed, and the voucher that refunded it.
    # from_drawer: paid from where this drawer's cash went (its safe, or the drawer),
    # so a recount finds that much less.
    Return = Struct.new(:order, :voucher, :amount_cents, :from_drawer, keyword_init: true)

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
        cash_cents: sum_for("cash") + invoice_sales_for("cash") + invoice_payments.sum(:amount_cents),
        cash_refunds_cents: refunds_for("cash"),
        instapay_cents: sum_for("instapay") + invoice_sales_for("instapay"),
        vodafone_cash_cents: sum_for("vodafone_cash") + invoice_sales_for("vodafone_cash"),
        driver_payout_cents: driver_payout_cents,
        paid_out_cents: @session&.paid_out_cents.to_i,
        returned_cents: returns.sum(&:amount_cents),
        returned_from_drawer_cents: returns.select(&:from_drawer).sum(&:amount_cents)
      )
    end

    # The delivery orders whose fee this drawer paid out to the driver (see
    # Order#apply_delivery_fee!). An order voided while the drawer was open is
    # refunded in full on its payment, so its fee is not a payout. One voided after
    # the close keeps its payment here (a voucher refunds it), so its fee stays too:
    # dropping it would raise the expected cash of a drawer already counted.
    def delivery_orders
      scope = Order.where("orders.delivery_fee_cents + orders.delivery_fee_discount_cents > 0")
      if @session
        scope.where(delivery_fee_drawer_session_id: @session.id)
             .where("orders.status <> 'cancelled' OR (#{REFUNDED_BY_VOUCHER_SQL})")
      elsif @user_id.present?
        scope.where.not(status: "cancelled").where(user_id: @user_id, created_at: range_start..range_end)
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

    # Orders this drawer was paid for, voided after it closed and refunded by voucher.
    def returns
      return [] unless @session

      @returns ||= returned_orders.flat_map do |order|
        order.refund_vouchers.includes(:treasury).map do |voucher|
          Return.new(order: order, voucher: voucher, amount_cents: share_of(voucher, order),
                     from_drawer: [@session.deposit_treasury_id, @session.treasury_id].include?(voucher.treasury_id))
        end
      end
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

    # The cash part of invoices paid by several methods: in the drawer of whoever
    # took it from the moment they took it, whether or not the rest is approved.
    def invoice_payments
      return CustomerInvoicePayment.none if @user_id.blank?

      CustomerInvoicePayment.received
        .where(payment_method: "cash", received_by_id: @user_id)
        .where(received_at: range_start..range_end)
        .includes(customer_invoice: :customer)
        .order(:received_at)
    end

    private

    REFUNDED_BY_VOUCHER_SQL = <<~SQL.squish.freeze
      EXISTS (SELECT 1 FROM payments kept WHERE kept.order_id = orders.id
        AND kept.cash_drawer_session_id = orders.delivery_fee_drawer_session_id
        AND kept.status IN ('completed', 'partially_refunded')
        AND kept.amount_cents > kept.refunded_amount_cents)
      AND EXISTS (SELECT 1 FROM payment_allocations refunds WHERE refunds.settles_type = 'Order'
        AND refunds.settles_id = orders.id AND refunds.payment_type = 'Voucher')
    SQL
    private_constant :REFUNDED_BY_VOUCHER_SQL

    def returned_orders
      Order.where(status: "cancelled", id: @session.payments.select(:order_id))
           .where(id: PaymentAllocation.where(settles_type: "Order", payment_type: "Voucher").select(:settles_id))
           .order(:created_at)
    end

    # An order paid in two drawers was refunded by one voucher; each drawer shows its
    # own part of it.
    def share_of(voucher, order)
      kept = order.payments.where(status: %w[completed partially_refunded]).where.not(cash_drawer_session_id: nil)
                  .group(:cash_drawer_session_id)
                  .sum(Arel.sql("payments.amount_cents - payments.refunded_amount_cents"))
      return voucher.amount_cents if kept.size <= 1 || kept.values.sum.zero?

      (voucher.amount_cents * Rational(kept[@session.id].to_i, kept.values.sum)).round
    end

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
