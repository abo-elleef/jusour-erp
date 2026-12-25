# frozen_string_literal: true

module StorefrontOrders
  # Cancels an invoice the customer paid by card on the website: Paymob gives
  # the money back first, then Sales::CancelCustomerInvoiceService undoes the
  # stock, the treasury and the journal. That order matters — a refund can't be
  # undone, but a refusal leaves everything here as it was.
  #
  # If the books fail after the refund, the refund is remembered on the web
  # order, staff are alerted, and cancelling again only does the books.
  class CancelPaidInvoice
    class Error < StandardError; end

    def self.call(...) = new(...).call

    def initialize(invoice:, user:, reason:)
      @invoice = invoice
      @user = user
      @reason = reason.to_s.strip
      @request = invoice.storefront_order_request
    end

    def call
      raise Error, error_text(:cancel_reason_required) if @reason.blank?

      blocked = @invoice.cancel_blocked_reason
      raise Error, error_text(blocked) if blocked

      refund = RefundPayment.call(request: @request, transaction_id: @request.paymob_transaction_id,
                                  amount_cents: @request.paid_amount_cents, user: @user)
      raise Error, refund.message unless refund.ok?

      cancel_books!
      @invoice
    end

    private

    def cancel_books!
      ActiveRecord::Base.transaction do
        Sales::CancelCustomerInvoiceService.new(@invoice.reload, @user, reason: @reason).call
        @request.reload.close_after_refund!
      end
    rescue Sales::CancelCustomerInvoiceService::Error, ActiveRecord::ActiveRecordError => e
      Rails.logger.error("[paymob] refunded but not cancelled, #{@request.token}: #{e.class}: #{e.message}")
      @request.reload.update!(status: "needs_attention", attention_reason: "refund_not_booked",
                              attention_detail: e.message.first(500))
      NotifyService.needs_attention(@request)
      raise Error, I18n.t("sales.storefront_orders.errors.refund_not_booked", detail: e.message.first(200))
    end

    def error_text(key) = I18n.t("sales.customer_invoices.errors.#{key}")
  end
end
