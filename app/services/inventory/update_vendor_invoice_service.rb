# frozen_string_literal: true

module Inventory
  class UpdateVendorInvoiceService
    class Error < StandardError; end

    def initialize(vendor_invoice, user, attributes, freight_amount_cents: 0, freight_treasury: nil)
      @invoice = vendor_invoice
      @user = user
      @attributes = attributes
      @freight_amount_cents = freight_amount_cents
      @freight_treasury = freight_treasury
      @stock_handler = VendorInvoiceStockHandler.new(@invoice, @user)
    end

    def call
      raise Error, I18n.t("inventory.vendor_invoices.errors.not_editable") unless @invoice.editable?

      old_ap_balance_cents = current_ap_balance_cents
      old_supplier = @invoice.supplier

      ActiveRecord::Base.transaction do
        Accounting::MatchSupplierPaymentsService.release!(@invoice)
        lines_to_reverse = @invoice.vendor_invoice_lines.includes(:stock_batch, :ingredient).to_a

        lines_to_reverse.each { |line| @stock_handler.reverse_line(line) }
        Accounting::SupplierApLedgerService.reverse_invoice!(invoice: @invoice, user: @user)

        @invoice.assign_attributes(@attributes)
        @invoice.save!

        @invoice.vendor_invoice_lines.each { |line| @stock_handler.receive_line(line) }
        @invoice.reload
        Accounting::SupplierApLedgerService.record_invoice!(invoice: @invoice, user: @user)
        Accounting::SyncVendorInvoiceFreightService.call(
          invoice: @invoice,
          user: @user,
          amount_cents: @freight_amount_cents,
          treasury: @freight_treasury
        )

        # What the payments cover depends on the new total, so they go back on:
        # any excess moves to the next open invoice, and a supplier changed on
        # the invoice leaves the money with the one it was paid to.
        @invoice.sync_payment_status!
        [old_supplier, @invoice.supplier].uniq.each { |s| Accounting::MatchSupplierPaymentsService.call(s) }
        @invoice.reload
      end

      # Checked after the transaction commits, so a rolled-back edit never
      # fires a false alert. Only the crossing (was >= 0, now negative) notifies
      # — once the supplier is already in credit, further edits don't re-alert.
      notify_if_balance_turned_negative!(old_ap_balance_cents)

      @invoice
    end

    private

    def current_ap_balance_cents
      @invoice.supplier.reload.ap_balance_cents
    end

    def notify_if_balance_turned_negative!(old_balance_cents)
      return unless old_balance_cents >= 0

      new_balance_cents = current_ap_balance_cents
      return unless new_balance_cents.negative?

      Accounting::NotifyVendorBalanceNegativeJob.perform_later(
        @invoice.supplier_id, @invoice.id, new_balance_cents
      )
    end
  end
end
