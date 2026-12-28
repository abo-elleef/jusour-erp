# frozen_string_literal: true

module Sales
  # Cancels a confirmed customer invoice by undoing what
  # Sales::ConfirmCustomerInvoiceService posted:
  #
  #   stock     — every unit sold goes back to the selling location, at the
  #               cost it left at, as a new FIFO batch (a customer_return row,
  #               so the movement stays visible in the ledger)
  #   money     — the ar_invoice row (on account) or the cash_sale row (cash /
  #               online paid on issue) is taken off its treasury and deleted,
  #               with the invoice's journal entries — the same delete-and-
  #               resync way Accounting::UndoVendorInvoiceService undoes a
  #               vendor invoice
  #   customer  — total_spent drops back
  #
  # An invoice paid by card on the website comes here only after the card was
  # refunded (StorefrontOrders::CancelPaidInvoice).
  #
  # A split invoice's payments were real money received, each with its own
  # voucher, so they stay in the books: taking the ar_invoice row back leaves
  # them as the customer's credit.
  #
  # Cash on delivery posted no money before dispatch, so only stock comes back —
  # plus any part paid from the customer's credit (an ar_invoice row, above).
  # Anything that built on the invoice (dispatch, a voucher, a credit note)
  # blocks it: see CustomerInvoice#cancel_blocked_reason.
  class CancelCustomerInvoiceService
    class Error < StandardError; end

    MONEY_KINDS = %w[ar_invoice cash_sale].freeze

    def initialize(invoice, user, reason:)
      @invoice = invoice
      @user = user
      @reason = reason.to_s.strip
    end

    def call
      ActiveRecord::Base.transaction do
        @invoice.lock!
        validate!

        return_stock!
        reverse_money!
        @invoice.customer.increment!(:total_spent_cents, -@invoice.total_cents) unless @invoice.cash_on_delivery?
        @invoice.update!(status: "void", shipping_status: nil,
                         voided_at: Time.current, voided_by: @user, void_reason: @reason)
      end

      @invoice
    end

    private

    def validate!
      if @reason.blank?
        raise Error, I18n.t("sales.customer_invoices.errors.cancel_reason_required",
                            default: "Write why the invoice is being cancelled.")
      end

      reason = @invoice.cancel_blocked_reason
      raise Error, I18n.t("sales.customer_invoices.errors.#{reason}") if reason
      raise Error, I18n.t("sales.customer_invoices.errors.cancel_refund_first") if @invoice.card_refund_due?
    end

    def return_stock!
      StockAdjustment.where(source: @invoice, adjustment_type: "customer_sale")
                     .includes(:ingredient).find_each do |sale|
        quantity = -sale.quantity_delta.to_d
        next unless quantity.positive?

        StockAdjustment.create!(
          ingredient: sale.ingredient, user: @user, location_id: sale.location_id,
          quantity_delta: quantity, adjustment_type: "customer_return",
          unit_cost_cents: sale.unit_cost_cents, source: @invoice,
          reason_notes: "Cancelled invoice #{@invoice.invoice_number}",
          maintain_batches: true
        )
      end
    end

    def reverse_money!
      TreasuryTransaction.where(source_record: @invoice, kind: MONEY_KINDS).find_each do |txn|
        txn.treasury.with_lock do
          txn.treasury.apply_balance_delta!(-txn.amount_cents)
          txn.destroy!
        end
      end
      Accounting::JournalEntryService.destroy_for_source!(@invoice)
    end
  end
end
