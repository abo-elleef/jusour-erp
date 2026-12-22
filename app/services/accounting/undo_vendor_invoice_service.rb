# frozen_string_literal: true

module Accounting
  # Fully undoes a vendor invoice's accounting side-effects:
  #   - the courier freight expense
  #   - the supplier AP invoice ledger row
  #   - related journal entries
  #
  # Money already paid stays paid: one voucher can cover many invoices, so its
  # share here moves on to the supplier's next open invoice, or waits on their
  # account. To take the money back, void the voucher.
  #
  # Stock received from the invoice is intentionally left in place
  # (same behaviour as the previous void action).
  class UndoVendorInvoiceService
    class Error < StandardError; end

    def initialize(invoice:, user:)
      @invoice = invoice
      @user = user
    end

    def call
      raise Error, I18n.t("flash.vendor_invoice.already_void") if @invoice.void?

      ActiveRecord::Base.transaction do
        MatchSupplierPaymentsService.release!(@invoice)

        clear_freight_expense!

        SupplierApLedgerService.reverse_invoice!(invoice: @invoice, user: @user)
        @invoice.update!(payment_status: "void", amount_paid_cents: 0)
        MatchSupplierPaymentsService.call(@invoice.supplier)
      end

      @invoice
    end

    private

    def clear_freight_expense!
      expense = @invoice.freight_expense
      return unless expense

      JournalEntryService.destroy_for_source!(expense)
      expense.destroy!
    end

  end
end
