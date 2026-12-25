# frozen_string_literal: true

module StorefrontOrders
  # Applies a Paymob transaction to its card order. The transaction comes from
  # the signed webhook (already HMAC-checked) or from our own inquiry, never
  # from the visitor's redirect. Safe to run twice for the same transaction.
  #
  #   success, right amount, order still open → paid, then AutoConfirm
  #   success, but wrong amount / order rejected / a second payment → needs_attention
  #   declined → payment_failed (the visitor may pay again)
  #   pending, refund, void → only logged
  class RecordPayment
    def self.call(...) = new(...).call

    def initialize(request:, transaction:, source:)
      @request = request
      @txn = transaction.to_h.with_indifferent_access
      @source = source
    end

    def call
      confirm = false
      @request.with_lock do
        @request.record_payment_event!(event)
        next if ignorable?

        unless success?
          @request.update!(status: "payment_failed") if @request.awaiting_payment?
          next
        end
        next if @request.paymob_transaction_id == txn_id || @request.refunded_transaction?(txn_id) # already applied

        if @request.paid?
          attention!(:duplicate_payment, "A second payment (#{txn_id}) arrived for an order already paid by #{@request.paymob_transaction_id}.")
          next
        end

        @request.update!(paid_at: Time.current, paid_amount_cents: @txn[:amount_cents].to_i,
                         paymob_transaction_id: txn_id, paymob_order_id: @txn.dig(:order, :id)&.to_s || @request.paymob_order_id)
        if !right_amount?
          attention!(:amount_mismatch, "Paid #{pounds(@txn[:amount_cents])} #{@txn[:currency]}, the order is #{pounds(@request.total_cents)} EGP.")
        elsif !open?
          attention!(:not_open, "Paid while the order was #{@request.status}.")
        else
          confirm = true
        end
      end
      AutoConfirm.call(request: @request) if confirm
      @request
    end

    private

    def txn_id = @txn[:id].to_s

    def success? = truthy?(@txn[:success])

    # Pending, refunds and voids change nothing here (refunds are booked by the
    # cancel & refund action, not by Paymob's echo of it).
    def ignorable?
      truthy?(@txn[:pending]) || truthy?(@txn[:is_refunded]) || truthy?(@txn[:is_voided]) ||
        truthy?(@txn[:is_refund]) || truthy?(@txn[:is_void]) || truthy?(@txn[:has_parent_transaction])
    end

    def right_amount?
      @txn[:amount_cents].to_i == @request.total_cents && @txn[:currency].to_s.upcase == "EGP"
    end

    # A card order that expired unpaid still takes a late, correct payment.
    def open?
      StorefrontOrderRequest::UNPAID_CARD_STATUSES.include?(@request.status) || @request.expired?
    end

    def attention!(reason, detail)
      @request.update!(status: "needs_attention", attention_reason: reason.to_s, attention_detail: detail)
      NotifyService.needs_attention(@request)
    end

    def event
      { "kind" => "transaction", "source" => @source, "transaction_id" => txn_id,
        "success" => success?, "pending" => truthy?(@txn[:pending]),
        "amount_cents" => @txn[:amount_cents].to_i, "currency" => @txn[:currency],
        "refunded" => truthy?(@txn[:is_refunded]), "voided" => truthy?(@txn[:is_voided]),
        "ignored" => (true if ignorable?),
        "message" => @txn.dig(:data, :message).to_s.first(120).presence }.compact
    end

    def pounds(cents) = format("%.2f", cents.to_i / 100.0)

    def truthy?(value) = ActiveModel::Type::Boolean.new.cast(value) == true
  end
end
