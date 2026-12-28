# frozen_string_literal: true

module Sales
  # The payments of a customer invoice paid by several methods
  # (CustomerInvoice::SPLIT): sending them, approving or rejecting each one, and
  # taking the invoice back to draft.
  #
  # Money is booked when it is ours, not when the invoice is confirmed: each
  # received payment issues a receipt voucher from the customer on the spot
  # (Dr its treasury / Cr the customer's account), and that credit is held for
  # this invoice (Customer#held_credit_cents). The approval that leaves nothing
  # waiting confirms the invoice, which charges the customer's account and so
  # uses the credit. Voiding or cancelling the invoice therefore leaves the
  # money as the customer's credit, to spend or be paid back.
  #
  # Every step locks the invoice first: two approvers clicking together must not
  # each see the other's payment as still waiting.
  class InvoicePayments
    class Error < StandardError; end

    def initialize(invoice, user)
      @invoice = invoice
      @user = user
    end

    # A draft's payments, checked and set going. Runs inside
    # ConfirmCustomerInvoiceService's transaction, with the invoice locked and
    # its credit part already fixed.
    def submit!(rest_cents:)
      payments = @invoice.invoice_payments.to_a
      validate_submission!(payments, rest_cents)

      payments.reject(&:received?).each do |payment|
        if payment.cash_on_delivery?
          reopen!(payment, CustomerInvoicePayment::ON_DELIVERY)
        elsif payment.requires_approval?
          reopen!(payment, CustomerInvoicePayment::PENDING)
        else
          receive!(payment)
        end
      end
    end

    # => the ConfirmCustomerInvoiceService result when this was the last one
    # waiting, nil while others still are.
    def approve!(payment_id)
      @invoice.with_lock do
        receive!(waiting_payment(payment_id))
        ConfirmCustomerInvoiceService.new(@invoice, @user).call if @invoice.pending_payments.empty?
      end
    end

    # The invoice goes back to draft with this payment marked. Received payments
    # stay received; the others are sent again with the corrected invoice.
    def reject!(payment_id)
      @invoice.with_lock do
        waiting_payment(payment_id).update!(status: CustomerInvoicePayment::REJECTED, rejected_by: @user, rejected_at: Time.current)
        back_to_draft!
      end
    end

    # Taken back before everyone approved, e.g. to add products.
    def withdraw!
      @invoice.with_lock do
        raise Error, I18n.t("sales.customer_invoices.errors.not_pending") unless @invoice.split? && @invoice.pending_payment_confirmation?

        back_to_draft!
      end
    end

    private

    def waiting_payment(payment_id)
      payment = @invoice.invoice_payments.find { |row| row.id == payment_id }
      unless @invoice.pending_payment_confirmation? && payment&.pending?
        raise Error, I18n.t("sales.customer_invoices.errors.payment_not_waiting")
      end

      payment
    end

    def back_to_draft!
      @invoice.invoice_payments.each do |payment|
        payment.update!(status: CustomerInvoicePayment::DRAFT) if payment.pending? || payment.on_delivery?
      end
      @invoice.update!(status: "draft")
    end

    def reopen!(payment, status)
      payment.update!(status: status, rejected_by: nil, rejected_at: nil)
    end

    def receive!(payment)
      treasury = payment.cash? ? SettlementTreasury.cash_treasury(@user, @invoice.company) : payment.sales_payment_method.treasury
      raise Error, I18n.t("sales.customer_invoices.errors.no_settlement_treasury") if treasury.blank?

      voucher = Accounting::RecordVoucherService.new(
        direction: Voucher::RECEIPT, treasury: treasury, user: @user, amount_cents: payment.amount_cents,
        voucher_date: Date.current, company: @invoice.company, party_type: "Customer", party_id: @invoice.customer_id,
        notes: I18n.t("sales.customer_invoices.payments.voucher_notes", number: @invoice.invoice_number, method: payment.method_label)
      ).call
      payment.update!(status: CustomerInvoicePayment::RECEIVED, voucher: voucher, received_by: @user,
                      received_at: Time.current, rejected_by: nil, rejected_at: nil)
      # The voucher moved the customer's balance through its own copy of it.
      @invoice.customer.reload
    end

    def validate_submission!(payments, rest_cents)
      fail_with(:no_payments) if payments.empty?

      sum = payments.sum(&:amount_cents)
      fail_with(:payments_mismatch, sum: amount(sum), rest: amount(rest_cents)) if sum != rest_cents

      on_delivery = payments.select(&:cash_on_delivery?)
      fail_with(:one_cod_payment) if on_delivery.many?
      fail_with(:cod_payment_needs_delivery) if on_delivery.any? && !@invoice.delivery?

      missing = payments.find { |payment| !payment.received? && payment.proof_missing? }
      fail_with(:payment_proof_missing, method: missing.method_label) if missing
    end

    def fail_with(key, **args) = raise(Error, I18n.t("sales.customer_invoices.errors.#{key}", **args))

    def amount(cents) = ApplicationController.helpers.format_amount(cents)
  end
end
