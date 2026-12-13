# frozen_string_literal: true

module Pos
  class PaymentsController < ApplicationController
    include OpenDrawerGate

    before_action :require_pos_access!
    before_action :set_order
    before_action :authorize_payment!
    before_action :require_open_drawer_for_payment!, only: :create
    # The area picked in the payment modal is saved first, so the check below sees it.
    before_action :apply_picked_delivery_area!, only: :create
    # Not on capture_stripe: by then the card is charged, and refusing would lose it.
    before_action :require_submittable_order!, only: %i[create stripe_intent]

    def create
      return refuse_negative_delivery_fee if delivery_fee_cents_param&.negative?

      @order.apply_delivery_fee!(delivery_fee_cents_param) unless delivery_fee_cents_param.nil?

      tip_cents = if params[:tip_pounds].present?
        (params[:tip_pounds].to_f * 100).round
      else
        params[:tip_cents].to_i
      end
      @order.update!(tip_cents: tip_cents) if tip_cents.positive?

      case params[:payment_method]
      when "cash", "instapay", "vodafone_cash"
        Payments::CashPaymentService.call(
          order: @order,
          amount_cents: (params[:amount_pounds].to_f * 100).round,
          tip_cents: 0,
          user: current_user,
          payment_method: params[:payment_method]
        )
      when "card"
        process_card_payment
      when "gift_card"
        process_gift_card
      when "staff_deduction"
        process_staff_meal
      end

      attach_tip_to_largest_payment(tip_cents)
      finalize_if_paid
      redirect_after_payment(notice: t("flash.pos.payment_recorded"))
    end

    def stripe_intent
      @order.recalculate_totals!
      result = Payments::StripeTerminalService.create_payment_intent(@order)
      render json: result.merge(success: true)
    end

    def capture_stripe
      intent = Payments::StripeTerminalService.capture_payment_intent(params[:payment_intent_id])
      @order.payments.create!(
        payment_method: "card",
        amount_cents: intent.amount,
        tip_cents: params[:tip_cents].to_i, # sent as cents from Stimulus card payment handler
        status: "completed",
        stripe_payment_intent_id: intent.id,
        stripe_charge_id: intent.latest_charge,
        processed_by_user: current_user,
        cash_drawer_session: current_user.open_cash_drawer_session(location: @order.location)
      )
      finalize_if_paid
      render json: { success: true, redirect_url: payment_return_path }
    end

    private

    def require_pos_access!
      return if current_user&.can_access_pos?

      flash[:alert] = t("flash.pos_access")
      redirect_to root_path
    end

    # Money of any kind is taken against a shift. Cash lands in a till, and a till is
    # only accountable while a drawer session is open for it: a payment taken without
    # one belongs to no count and silently skews the drawer's expected cash at close.
    # InstaPay and Vodafone Cash never touch the till, but the drawer's digital totals
    # are built from its payments and posted to the wallets when it closes, so one
    # taken without a drawer never reaches them. (Fixing one afterwards is an admin
    # job — Admin::Accounting::CashDrawerController#attach_payments.)
    def require_open_drawer_for_payment!
      return if current_user.open_cash_drawer_session(location: @order.location)

      alert = if params[:payment_method].to_s == "cash"
                t("flash.pos.shift.no_open_drawer_for_cash")
              else
                t("flash.pos.shift.no_open_drawer_to_order")
              end
      refuse_without_drawer(alert)
    end

    # A draft is submitted the moment it is paid off. Check that it can be (a table
    # order has its table number, a delivery its address) before any money is taken:
    # otherwise the payment is saved, the submit fails, and the order sits paid in the
    # cart while the kitchen never gets a ticket. Orders already submitted were
    # checked when they went to the kitchen.
    def require_submittable_order!
      # An unlocked placed order is mid-edit: the kitchen has the old version. It is
      # placed again first, so the money and the tickets agree.
      return refuse_unsubmittable_order(t("flash.pos.finish_editing_first")) if @order.editing_placed?
      # Placed orders too: an order placed before the branch made the area
      # compulsory (or by a path that skips it) is caught when its money is taken.
      if @order.needs_delivery_area?
        return refuse_unsubmittable_order(t("order.submit.errors.delivery_area_required"))
      end
      # Pickup and dine-in at a branch that asks for the customer: the Charge
      # button opens the phone popup first; this catches every other way in.
      if @order.needs_customer_before_payment?
        key = @order.customer_skippable? ? "customer_or_skip_required" : "customer_required"
        return refuse_unsubmittable_order(t("order.submit.errors.#{key}"))
      end
      return unless @order.draft?

      Orders::SubmitService.validate_fulfillment!(@order)
    rescue Orders::SubmitService::InvalidFulfillment => e
      refuse_unsubmittable_order(e.message)
    end

    # The delivery area picked at the top of the payment modal (sent with every
    # payment form). Only a record of the choice: the fee rides separately.
    def apply_picked_delivery_area!
      area_id = params[:delivery_area_id].presence
      return if area_id.nil? || !@order.delivery? || @order.delivery_area_id.to_s == area_id.to_s
      return if @order.update(delivery_area_id: area_id)

      message = @order.errors.full_messages.to_sentence
      @order.restore_attributes
      refuse_unsubmittable_order(message)
    end

    def refuse_unsubmittable_order(message)
      respond_to do |format|
        format.json { render json: { success: false, error: message }, status: :unprocessable_entity }
        format.turbo_stream do
          render turbo_stream: turbo_stream.append("toast-container", partial: "shared/toast",
                                                                      locals: { message: message, type: :alert }),
                 status: :unprocessable_entity
        end
        format.any { redirect_back fallback_location: pos_path, alert: message, status: :see_other }
      end
    end

    def set_order
      order_id = params[:order_id].presence || session[:checkout_order_id].presence || session[:current_order_id]
      @order = Order.find(order_id)
    end

    def authorize_payment!
      if @order.draft?
        authorize @order, :update?
      else
        authorize @order, :record_payment?
      end
    end

    # Sent by the payment modal on delivery orders; nil when absent, so every
    # other caller leaves the fee alone.
    def delivery_fee_cents_param
      return @delivery_fee_cents_param if defined?(@delivery_fee_cents_param)

      @delivery_fee_cents_param = Order.delivery_fee_cents_from(params[:delivery_fee_pounds])
    end

    def refuse_negative_delivery_fee
      redirect_back fallback_location: payment_return_path, alert: t("flash.pos.negative_delivery_fee")
    end

    def process_card_payment
      # Handled via stripe_intent + capture_stripe
    end

    def process_staff_meal
      staff_user = User.find(params[:staff_meal_user_id])
      treasury   = Treasury.default_treasury
      raise ActiveRecord::RecordNotFound, "No default treasury configured" unless treasury

      Payments::StaffMealPaymentService.call(
        order: @order,
        staff_meal_user: staff_user,
        treasury: treasury,
        processed_by: current_user
      )
    end

    def process_gift_card
      card = GiftCard.active.find_by!(code: params[:gift_card_code])
      amount = [params[:amount_cents].to_i, card.balance_cents, @order.amount_due_cents].min
      card.redeem!(amount)
      @order.payments.create!(
        payment_method: "gift_card",
        amount_cents: amount,
        status: "completed",
        processed_by_user: current_user,
        cash_drawer_session: current_user.open_cash_drawer_session(location: @order.location)
      )
    end

    def attach_tip_to_largest_payment(tip_cents)
      return unless tip_cents.positive?

      payment = @order.payments.order(amount_cents: :desc).first
      payment&.update!(tip_cents: tip_cents)
    end

    def finalize_if_paid
      return unless @order.fully_paid?

      # Printing happens once, when the order is placed. Paying a cart that was never
      # placed places it, so this payment prints the receipt and the kitchen / bar
      # tickets (unless the tickets already went out: they must not reach the kitchen
      # twice). Paying an order placed earlier only takes the money; the cashier can
      # reprint its receipt from the order page.
      placing = @order.draft?
      Orders::FinalizePaidService.call(@order, dispatch_production: @order.kitchen_sent_at.nil?)
      Printing::PrintReceiptJob.perform_later(@order.id) if placing
      clear_cart_sessions
      Receipts::SendReceiptJob.perform_later(@order.id, params[:receipt_method], params[:receipt_recipient]) if params[:receipt_method].present?
    end

    def clear_cart_sessions
      session.delete(:current_order_id) if session[:current_order_id] == @order.id
      session.delete(:checkout_order_id) if session[:checkout_order_id] == @order.id
    end

    def checkout_payment?
      session[:checkout_order_id] == @order.id
    end

    def payment_return_path
      if checkout_payment?
        @order.fully_paid? ? pos_orders_path(order_type: @order.order_type) : pos_order_path(@order)
      else
        pos_path
      end
    end

    def redirect_after_payment(notice:)
      redirect_to payment_return_path, notice: notice
    end
  end
end
