# frozen_string_literal: true

module StorefrontOrders
  # Gives one Paymob card payment back in full. Touches no books: callers
  # (CancelPaidInvoice, RefundOrder) deal with the invoice and the order.
  #
  # Money must never go back twice, so every call first asks Paymob what it
  # already returned. That covers a retry after a timeout and a refund or void
  # someone made in the Paymob dashboard: it is recorded, not repeated.
  #
  # refund_started_at is the claim: set before Paymob is called, cleared once
  # the outcome is known. When Paymob doesn't answer it stays, so the order
  # can't be invoiced or shipped until someone presses refund again and the
  # look-up settles it.
  class RefundPayment
    Result = Struct.new(:error, :detail, keyword_init: true) do
      def ok? = error.nil?

      def message
        I18n.t("sales.storefront_orders.errors.#{error}", detail: detail)
      end
    end

    def self.call(...) = new(...).call

    def initialize(request:, transaction_id:, amount_cents:, user:)
      @request = request
      @transaction_id = transaction_id.to_s
      @amount_cents = amount_cents.to_i
      @user = user
    end

    def call
      account = PaymentGatewayAccount.paymob
      return failure(:refund_no_account) if account.nil? || account.secret_key.blank? || account.api_key.blank?

      claimed = claim!
      return claimed if claimed

      client = Paymob::Client.new(account)
      paid = client.transaction(@transaction_id).with_indifferent_access
      return release(:refund_unknown_payment) unless paid[:id].to_s == @transaction_id

      returned = returned_cents(paid)
      return record!(paid[:id], "already") if returned >= @amount_cents
      return release(:refund_partly_done) if returned.positive? || truthy?(paid[:is_refunded])

      refund = client.refund(transaction_id: @transaction_id, amount_cents: @amount_cents).with_indifferent_access
      return unclear("pending") if truthy?(refund[:pending])
      return release(:refund_refused, refund.dig(:data, :message)) unless truthy?(refund[:success])

      record!(refund[:id], "refunded")
    rescue Paymob::NoAnswer => e
      unclear(e.message)
    rescue Paymob::Error => e
      release(:refund_refused, e.reason || e.message, log_as: e.message)
    end

    private

    # nil when this call may go ahead.
    def claim!
      @request.with_lock do
        next Result.new if @request.refunded_transaction?(@transaction_id)
        next failure(:refund_in_progress) if @request.refund_in_progress?

        @request.update!(refund_started_at: Time.current)
        nil
      end
    end

    def returned_cents(paid)
      return @amount_cents if truthy?(paid[:is_voided])

      paid[:refunded_amount_cents].to_i
    end

    def record!(refund_id, how)
      @request.with_lock do
        entry = { "amount_cents" => @amount_cents, "refund_id" => refund_id.to_s, "how" => how,
                  "at" => Time.current.iso8601, "by_id" => @user&.id }
        @request.update!(card_refunds: @request.card_refunds.merge(@transaction_id => entry), refund_started_at: nil)
        log("refund", "message" => how, "amount_cents" => @amount_cents)
        AuditLogEntry.record!(action: "storefront_order.refund", record: @request, user: @user,
                              changes_snapshot: entry.merge("transaction_id" => @transaction_id))
      end
      Result.new
    end

    # Paymob gave a definite no: nothing was returned, the claim is dropped.
    def release(error, detail = nil, log_as: detail)
      @request.update!(refund_started_at: nil)
      log("refund_failed", "error" => (log_as.presence || error).to_s.first(300))
      failure(error, detail.to_s.first(200).presence || "—")
    end

    # The refund may or may not have gone through: the claim stays.
    def unclear(detail)
      log("refund_unclear", "error" => detail.to_s.first(300))
      failure(:refund_unclear)
    end

    def log(kind, extra)
      @request.record_payment_event!({ "kind" => kind, "transaction_id" => @transaction_id }.merge(extra))
    end

    def failure(error, detail = nil) = Result.new(error: error, detail: detail)

    def truthy?(value) = ActiveModel::Type::Boolean.new.cast(value) == true
  end
end
