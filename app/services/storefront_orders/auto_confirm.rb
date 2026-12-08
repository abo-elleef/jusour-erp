# frozen_string_literal: true

module StorefrontOrders
  # A card order Paymob has paid skips sales review: it becomes an invoice
  # recorded by the web rep and is confirmed at once. Its payment method is the
  # company's Paymob method (requires_approval false), so
  # Sales::ConfirmCustomerInvoiceService settles it on the spot — stock leaves,
  # the money lands in the Paymob treasury, revenue is journaled, and a
  # delivery goes to waiting for shipping (whose staff are notified there).
  #
  # Convert and confirm are one transaction: if either fails nothing is kept,
  # the order is parked as needs_attention and the web rep is alerted. The
  # customer's money is safe at Paymob; staff can retry from the web order.
  class AutoConfirm
    class Failed < StandardError
      attr_reader :reason

      def initialize(reason, message)
        @reason = reason
        super(message)
      end
    end

    def self.call(...) = new(...).call

    def initialize(request:)
      @request = request
    end

    def call
      user = @request.storefront.web_rep_user
      invoice = nil
      ActiveRecord::Base.transaction do
        raise Failed.new(:confirm_failed, "The storefront has no web orders owner.") if user.nil?

        result = ConvertService.call(request: @request, user: user)
        raise Failed.new(:invoice_failed, Array(result.details).join(", ").presence || result.error.to_s) unless result.ok?

        invoice = result.invoice
        Sales::ConfirmCustomerInvoiceService.new(invoice, user).call
        raise Failed.new(:confirm_failed, "The invoice was not settled.") unless invoice.reload.confirmed? && invoice.payment_status == "paid"
      end
      NotifyService.paid(@request.reload)
      invoice
    rescue Failed, Sales::ConfirmCustomerInvoiceService::Error, ActiveRecord::ActiveRecordError => e
      reason = e.respond_to?(:reason) ? e.reason : :confirm_failed
      Rails.logger.error("[paymob] auto-confirm failed for #{@request.token}: #{e.class}: #{e.message}")
      @request.reload.update!(status: "needs_attention", attention_reason: reason.to_s, attention_detail: e.message.first(500))
      NotifyService.needs_attention(@request)
      nil
    end
  end
end
