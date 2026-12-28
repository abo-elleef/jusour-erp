# frozen_string_literal: true

module Sales
  # Marks a confirmed delivery invoice as handed to its shipping company.
  #
  # For cash-on-delivery this is the moment the shipping company becomes
  # accountable for the order value — nobody held our cash before now, so
  # this is also where revenue gets recognised (see
  # Accounting::ShippingCompanyLedgerService#charge!). For a delivery that
  # already settled online, dispatch is a pure fulfillment stamp — the money
  # reached a treasury straight from the customer at approval time, and the
  # shipping company never touches it.
  #
  # Separately, and regardless of payment method, dispatch is also where
  # Bazzar accrues the courier's standard delivery-fee cut (see
  # Accounting::ShippingCompanyLedgerService#accrue_delivery_fee!) — the
  # courier is always paid the standard fee, even when a promo waived it for
  # the customer.
  class DispatchCustomerInvoiceService
    class Error < StandardError; end

    def initialize(invoice, user)
      @invoice = invoice
      @user = user
    end

    def call
      validate!

      ActiveRecord::Base.transaction do
        ledger_service = Accounting::ShippingCompanyLedgerService.new(@invoice.shipping_company)

        # Bazzar owes the courier their standard cut regardless of payment
        # method or promo — unconditional, separate from the COD charge below.
        if @invoice.standard_delivery_fee_cents.positive?
          ledger_service.accrue_delivery_fee!(
            amount_cents: @invoice.standard_delivery_fee_cents, user: @user,
            occurred_on: Date.current, source: @invoice,
            description: I18n.t("accounting.shipping_company_ledger.fee_payable_for_invoice",
                                invoice_number: @invoice.invoice_number,
                                default: "Delivery fee payable — invoice #{@invoice.invoice_number}")
          )
        end

        if @invoice.cash_on_delivery? || @invoice.cod_collect_cents.positive?
          # The courier collects what the customer's credit, or the other
          # payments of a split invoice, didn't already pay.
          # Nothing to collect on a zero-total invoice: no courier charge.
          if @invoice.cod_collect_cents.positive?
            ledger_service.charge!(
              amount_cents: @invoice.cod_collect_cents, user: @user,
              occurred_on: Date.current, source: @invoice,
              description: I18n.t("accounting.shipping_company_ledger.dispatch_charge_for_invoice",
                                  invoice_number: @invoice.invoice_number,
                                  default: "COD dispatch — invoice #{@invoice.invoice_number}")
            )
          end
          @invoice.update!(dispatched_at: Time.current, shipping_status: "shipped",
                           payment_status: "paid", amount_paid_cents: @invoice.total_cents)
        else
          @invoice.update!(dispatched_at: Time.current, shipping_status: "shipped")
        end
      end

      @invoice
    end

    private

    def validate!
      raise Error, I18n.t("sales.customer_invoices.errors.not_confirmed", default: "Only a confirmed invoice can be dispatched.") unless @invoice.confirmed?
      raise Error, I18n.t("sales.customer_invoices.errors.not_delivery", default: "Only a delivery invoice can be dispatched.") unless @invoice.delivery?
      raise Error, I18n.t("sales.customer_invoices.errors.no_shipping_company", default: "A shipping company is required before dispatch.") if @invoice.shipping_company.blank?
      raise Error, I18n.t("sales.customer_invoices.errors.already_dispatched", default: "This invoice was already dispatched.") if @invoice.dispatched?
      raise Error, I18n.t("sales.customer_invoices.errors.card_refund_started") if @invoice.card_refund_started?
    end
  end
end
