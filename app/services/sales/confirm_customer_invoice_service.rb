# frozen_string_literal: true

module Sales
  # Confirms a draft customer invoice and deducts the sold stock FIFO from the
  # selling location.
  #
  # How the money is recognised depends on how the sale was settled:
  #
  #   on_account        — runs the two-limit credit check and raises Accounts Receivable
  #   cash               — banks the money straight into a treasury, no receivable at all
  #   online             — same as cash, but only once someone with sales:confirm_payments
  #                        has approved it (see the pending_payment_confirmation gate below),
  #                        unless its method settles at once (requires_approval false —
  #                        a card machine), which settles on confirm just like cash
  #   cash_on_delivery   — confirms (stock leaves) but settles nowhere yet; the shipping
  #                        company isn't charged until Sales::DispatchCustomerInvoiceService
  #                        runs, because nobody is holding our cash until then
  #   customer_credit    — spends credit the customer already holds: the sale is charged
  #                        to AR like on_account, but only when the AR balance is negative
  #                        by at least the total, so it lands at or below zero and the
  #                        invoice is paid at once. Refused (nothing changes) otherwise.
  #
  #   split              — several payments, each received or approved on its own
  #                        (Sales::InvoicePayments). Waits while any needs approval;
  #                        then charges the customer's account with what they paid,
  #                        and leaves a cash-on-delivery part for dispatch
  #
  # Cash, online and cash on delivery can also use the customer's credit first
  # (use_customer_credit): that part is charged to AR as above, and the method
  # collects only the rest. The amount is fixed on confirm — for a payment that
  # needs approval, on submission, where the pending invoice holds it
  # (Customer#available_credit_cents) until it is approved or rejected.
  #
  # The paid-now paths exist because the whole distribution vertical sells this way:
  # a doctor at the counter pays cash or by wallet and walks out. Routing that
  # through AR would raise a debt and clear it in the same breath, and their
  # statements would read as though they were forever in and out of arrears.
  #
  # Cost/COGS is deliberately NOT posted to the ledger here (step-2 decision) —
  # only the physical stock leaves; margin is finalized later via landed cost.
  class ConfirmCustomerInvoiceService
    class Error < StandardError; end
    class CreditBlocked < Error; end

    Result = Struct.new(:invoice, :credit_warning, :pending_confirmation, keyword_init: true)

    def initialize(invoice, user)
      @invoice = invoice
      @user = user
    end

    def call
      validate!

      result = ActiveRecord::Base.transaction do
        lock_split_invoice!
        resolve_credit_split!
        validate_payment_proof!
        confirm!
      end
      Sales::NotifyService.deliver_payment_pending(@invoice) if result.pending_confirmation
      result
    rescue InvoicePayments::Error => e
      raise Error, e.message
    end

    private

    # A second click, or another approver, waits here and then sees the first
    # one's result.
    def lock_split_invoice!
      return unless @invoice.split?

      @invoice.lock!
      validate!
    end

    def confirm!
      # First time an online-payment draft that needs approval is confirmed: park it
      # instead of settling anything. Calling this again once it's
      # pending_payment_confirmation (i.e. the approve action) falls through
      # to settle_now! below, same as cash always has.
      if @invoice.draft? && @invoice.requires_payment_approval?
        @invoice.update!(status: "pending_payment_confirmation")
        return Result.new(invoice: @invoice, credit_warning: false, pending_confirmation: true)
      end

      return split_confirm! if @invoice.split?
      return on_account_confirm! if @invoice.on_account?
      return cod_confirm! if @invoice.cash_on_delivery?
      return customer_credit_confirm! if @invoice.customer_credit?

      settle_now!
    end

    # Fixes how much of the invoice the customer's credit pays. The AR treasury
    # stays locked until the confirm commits, so two invoices can't take the
    # same credit.
    def resolve_credit_split!
      return unless @invoice.use_customer_credit? && @invoice.total_cents.positive?

      customer = @invoice.customer
      customer.ar_treasury&.lock!

      if @invoice.pending_payment_confirmation?
        # Payments received for a split invoice are on the same account, but are
        # not the credit it was holding.
        available_cents = [customer.credit_left_for_held_invoice_cents(@invoice) - @invoice.received_payments_cents, 0].max
        # The customer already paid the rest, so the split can't move now.
        return if available_cents >= @invoice.customer_credit_cents

        raise Error, I18n.t("sales.customer_invoices.errors.held_credit_gone",
                            available: format_amount(available_cents), needed: format_amount(@invoice.customer_credit_cents))
      end

      available_cents = customer.available_credit_cents
      raise Error, I18n.t("sales.customer_invoices.errors.no_customer_credit") if available_cents.zero?

      if @invoice.split?
        @invoice.customer_credit_cents = @invoice.credit_part_cents
      elsif available_cents >= @invoice.total_cents
        @invoice.assign_attributes(payment_method: CustomerInvoice::CUSTOMER_CREDIT, sales_payment_method: nil,
                                   use_customer_credit: false)
      else
        @invoice.customer_credit_cents = available_cents
      end
    end

    # The part of a split invoice its customer's credit pays: Dr AR / Cr Revenue.
    def charge_credit_part!
      return unless @invoice.customer_credit_cents.positive?

      Accounting::CustomerArLedgerService.new(@invoice.customer).charge!(
        amount_cents: @invoice.customer_credit_cents, user: @user, occurred_on: @invoice.invoice_date, source: @invoice,
        description: I18n.t("sales.customer_invoices.customer_credit_part_description",
                            number: @invoice.invoice_number, total: format_amount(@invoice.total_cents))
      )
    end

    # Several payments: a draft sends them (cash is received there and then),
    # and the invoice waits until none needs approval. What was received is
    # already the customer's credit, so the sale is charged to their account and
    # uses it, together with any older credit the invoice holds. The courier
    # collects a cash-on-delivery part, charged at dispatch.
    def split_confirm!
      if @invoice.draft?
        InvoicePayments.new(@invoice, @user).submit!(rest_cents: @invoice.total_cents - @invoice.customer_credit_cents)
        if @invoice.pending_payments.any?
          @invoice.update!(status: "pending_payment_confirmation")
          return Result.new(invoice: @invoice, credit_warning: false, pending_confirmation: true)
        end
      elsif @invoice.pending_payments.any?
        raise Error, I18n.t("sales.customer_invoices.errors.payments_still_waiting")
      end

      paid_cents = @invoice.customer_credit_cents + @invoice.received_payments_cents
      deduct_stock!
      if paid_cents.positive?
        Accounting::CustomerArLedgerService.new(@invoice.customer).charge!(
          amount_cents: paid_cents, user: @user, occurred_on: @invoice.invoice_date, source: @invoice,
          description: I18n.t("sales.customer_invoices.payments.charge_description", number: @invoice.invoice_number)
        )
      end
      @invoice.update!(status: "confirmed", confirmed_at: Time.current, amount_paid_cents: paid_cents,
                       payment_status: if paid_cents >= @invoice.total_cents then "paid"
                                       else (paid_cents.positive? ? "partially_paid" : "unpaid")
                                       end)
      @invoice.customer.increment!(:total_spent_cents, @invoice.total_cents)
      Result.new(invoice: @invoice, credit_warning: false)
    end

    def on_account_confirm!
      customer = @invoice.customer

      # Two-limit credit control against the balance this invoice would create,
      # once invoices awaiting approval take the credit they hold.
      prospective = customer.ar_balance_cents + customer.held_credit_cents + @invoice.total_cents
      status = customer.credit_status_for(prospective)
      if status == :blocked
        raise CreditBlocked, I18n.t("sales.customer_invoices.errors.credit_blocked",
                                    default: "This sale exceeds the customer's credit limit.")
      end

      ActiveRecord::Base.transaction do
        deduct_stock!
        # A zero-total sale (free samples, fully discounted) owes nothing:
        # there is no receivable to raise, and a 0 treasury row is invalid.
        if @invoice.total_cents.positive?
          Accounting::CustomerArLedgerService.new(customer).charge!(
            amount_cents: @invoice.total_cents,
            user: @user,
            occurred_on: @invoice.invoice_date,
            source: @invoice
          )
        end
        # Nothing owed on a zero-total sale, so it is not "unpaid".
        @invoice.update!(status: "confirmed", confirmed_at: Time.current,
                         payment_status: @invoice.total_cents.positive? ? "unpaid" : "paid")
        customer.increment!(:total_spent_cents, @invoice.total_cents)
      end

      Result.new(invoice: @invoice, credit_warning: status == :warning)
    end

    # Paid from the customer's existing credit. The money already reached us
    # (a refund we owe them, via a credit note), so nothing reaches a treasury:
    # the sale is charged to AR (Dr AR / Cr Revenue) and eats into the credit.
    # The AR treasury is locked while the credit is checked, so two invoices
    # can't both spend the same credit.
    def customer_credit_confirm!
      amount_cents = @invoice.total_cents
      return settle_free! unless amount_cents.positive?

      customer = @invoice.customer
      ActiveRecord::Base.transaction do
        ar = customer.ar_treasury
        ar&.lock!
        available_cents = customer.available_credit_cents(except: @invoice)
        if available_cents < amount_cents
          raise Error, I18n.t("sales.customer_invoices.errors.insufficient_customer_credit",
                              available: format_amount(available_cents), total: format_amount(amount_cents),
                              default: "The customer's credit (#{format_amount(available_cents)}) doesn't cover this invoice (#{format_amount(amount_cents)}).")
        end

        deduct_stock!
        Accounting::CustomerArLedgerService.new(customer).charge!(
          amount_cents: amount_cents, user: @user, occurred_on: @invoice.invoice_date, source: @invoice,
          description: I18n.t("sales.customer_invoices.customer_credit_description",
                              number: @invoice.invoice_number,
                              default: "Paid from customer credit — #{@invoice.invoice_number}")
        )
        @invoice.update!(status: "confirmed", payment_status: "paid",
                         amount_paid_cents: amount_cents, confirmed_at: Time.current)
        customer.increment!(:total_spent_cents, amount_cents)
      end

      Result.new(invoice: @invoice, credit_warning: false)
    end

    def format_amount(cents)
      ApplicationController.helpers.format_amount(cents)
    end

    # Cash-on-delivery: the sale is real and the goods leave now, but nobody is
    # holding our cash yet — the shipping company only becomes accountable for
    # it at dispatch (Sales::DispatchCustomerInvoiceService). No treasury, no
    # revenue posted here; payment_status stays "unpaid" until then. Only a part
    # paid from the customer's credit is settled now.
    def cod_confirm!
      ActiveRecord::Base.transaction do
        deduct_stock!
        credit_cents = @invoice.customer_credit_cents
        @invoice.update!(status: "confirmed", confirmed_at: Time.current, amount_paid_cents: credit_cents,
                         payment_status: credit_cents.positive? ? "partially_paid" : "unpaid")
        charge_credit_part!
      end

      Result.new(invoice: @invoice, credit_warning: false)
    end

    # Money in hand: it goes into the treasury for the method used, revenue is
    # recognised against it, and the invoice is settled on the spot. No credit
    # check — nothing is being extended.
    def settle_now!
      amount_cents = @invoice.total_cents - @invoice.customer_credit_cents
      return settle_free! unless amount_cents.positive?

      treasury = @invoice.treasury || SettlementTreasury.for(invoice: @invoice, user: @user)
      if treasury.blank?
        raise Error, I18n.t("sales.customer_invoices.errors.no_settlement_treasury",
                            default: "No treasury is set up to receive this payment method.")
      end

      ActiveRecord::Base.transaction do
        deduct_stock!
        treasury.with_lock do
          treasury.apply_balance_delta!(amount_cents)
          TreasuryTransaction.create!(
            treasury: treasury, user: @user, amount_cents: amount_cents, kind: "cash_sale",
            description: I18n.t("sales.customer_invoices.treasury_description",
                                number: @invoice.invoice_number,
                                default: "Sale #{@invoice.invoice_number}"),
            occurred_on: @invoice.invoice_date, source_record: @invoice,
            balance_after_cents: treasury.balance_cents
          )
        end
        Accounting::JournalEntryService.record_customer_cash_sale!(
          source: @invoice, treasury: treasury, date: @invoice.invoice_date,
          user: @user, amount_cents: amount_cents
        )
        # After the cash entry, which clears the invoice's earlier entries first.
        charge_credit_part!
        @invoice.update!(status: "confirmed", payment_status: "paid",
                         amount_paid_cents: @invoice.total_cents, treasury: treasury,
                         confirmed_at: Time.current)
        @invoice.customer.increment!(:total_spent_cents, @invoice.total_cents)
      end

      Result.new(invoice: @invoice, credit_warning: false)
    end

    # Zero-total sale: the goods leave but no money moves, so no treasury,
    # no treasury row (0 is invalid there) and no journal entry.
    def settle_free!
      ActiveRecord::Base.transaction do
        deduct_stock!
        @invoice.update!(status: "confirmed", payment_status: "paid",
                         amount_paid_cents: 0, confirmed_at: Time.current)
      end

      Result.new(invoice: @invoice, credit_warning: false)
    end

    def validate!
      # A draft starts the flow; pending_payment_confirmation is the same
      # invoice coming back through on approval. Historical/confirmed/void
      # can't be (re-)confirmed.
      unless @invoice.draft? || @invoice.pending_payment_confirmation?
        raise Error, I18n.t("sales.customer_invoices.errors.not_draft", default: "Only a draft invoice can be confirmed.")
      end
      raise Error, I18n.t("sales.customer_invoices.errors.no_lines", default: "Add at least one line before confirming.") if @invoice.customer_invoice_lines.empty?
      raise Error, I18n.t("sales.customer_invoices.errors.no_location", default: "A selling location is required.") if @invoice.location.blank?
    end

    def validate_payment_proof!
      # Only a draft is checked: an invoice already waiting for approval was
      # submitted under the old rule (or with its image) and must still be
      # approvable.
      if @invoice.draft? && @invoice.payment_proof_missing?
        raise Error, I18n.t("sales.customer_invoices.errors.payment_proof_missing",
                            method: @invoice.sales_payment_method.name,
                            default: "Attach the payment proof image before confirming.")
      end
    end

    def deduct_stock!
      @invoice.customer_invoice_lines.includes(:ingredient).each do |line|
        quantity = line.base_quantity
        next if quantity <= 0

        deduct_fifo(line.ingredient, quantity)
      end
    end

    # Consume the sold quantity from the selling location's FIFO batches and record
    # a location-scoped adjustment so on-hand drops. (On-hand may go negative — the
    # app permits that; a low-stock alert fires if warranted.)
    def deduct_fifo(ingredient, quantity)
      # Read before the draw-down below moves the average it is taken from.
      unit_cost_cents = Inventory::LocationUnitCost.call(ingredient: ingredient, location: @invoice.location)
      previous_on_hand = Inventory::LowStockAlert.on_hand_of(ingredient)
      Inventory::BatchLedger.draw(Inventory::BatchLedger.batches_at(ingredient, @invoice.location), quantity)

      StockAdjustment.create!(
        ingredient: ingredient,
        user: @user,
        location: @invoice.location,
        quantity_delta: -quantity,
        unit_cost_cents: unit_cost_cents,
        adjustment_type: "customer_sale",
        source: @invoice,
        reason_notes: "Sold via invoice #{@invoice.invoice_number}"
      )

      Inventory::LowStockAlert.after_drop(ingredient.reload, previous_on_hand)
    end
  end
end
