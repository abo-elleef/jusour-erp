# frozen_string_literal: true

module Accounting
  # Closes a supplier's open invoices, oldest first, with whatever has been paid
  # or credited to the supplier and is not on an invoice yet.
  #
  # Nobody picks the invoice a supplier payment is for. Everything that lowers
  # what we owe them counts the same: a payment voucher to their account, a
  # credit note tied to no invoice, a journal entry on their payable. So this
  # runs after anything that changes either side (a voucher, an invoice, a credit
  # note, a journal entry), and money paid ahead closes the next invoice when it
  # arrives.
  #
  # It only records which invoice the money landed on. The cash, the supplier's
  # balance and the journal entry were written by the document itself, and the
  # payable is the same account whichever invoice is picked, so none is touched.
  class MatchSupplierPaymentsService
    # What this service places on invoices, and so may take back off them.
    # VendorInvoicePayment rows are the pre-voucher history and stay put.
    PAYMENT_TYPES = %w[Voucher VendorCreditNote JournalEntry].freeze

    Source = Struct.new(:payment, :date, :left_cents)

    class << self
      def call(supplier) = new(supplier).call

      # In the order money is applied to them.
      def open_invoices_for(supplier)
        supplier.vendor_invoices.posted.outstanding
          .order(:invoice_date, :created_at, :id).select(&:payable?)
      end

      # Takes matched money back off an invoice, newest first, up to `cents`
      # (everything when nil). It stays paid to the supplier, free to be matched
      # again. A voucher that named no party gets the supplier as one, or its
      # money could not be found afterwards.
      def release!(invoice, cents: nil)
        remaining = cents || Float::INFINITY

        releasable(invoice).order(created_at: :desc, id: :desc).includes(:payment).each do |allocation|
          break if remaining <= 0

          payment = allocation.payment
          next if payment.is_a?(::Voucher) && payment.backfilled?

          taken = [allocation.amount_cents, remaining].min
          remaining -= taken
          if payment.is_a?(::Voucher) && payment.party_id.nil?
            payment.update_columns(party_type: "Supplier", party_id: invoice.supplier_id, updated_at: Time.current)
          end
          settle!(invoice, payment, -taken)
          taken == allocation.amount_cents ? allocation.destroy! : allocation.update!(amount_cents: allocation.amount_cents - taken)
        end
      end

      def releasable(invoice)
        ::PaymentAllocation.for_settled(invoice).where(payment_type: PAYMENT_TYPES)
      end

      # Only the settled amounts and the status. A full save would recompute the
      # total from the lines and re-validate invoices years old.
      def settle!(invoice, payment, cents)
        column = payment.is_a?(::VendorCreditNote) ? :credit_applied_cents : :amount_paid_cents
        invoice[column] = [invoice[column] + cents, 0].max
        invoice.payment_status = invoice.settled_payment_status
        invoice.update_columns(column => invoice[column], payment_status: invoice.payment_status,
                               updated_at: Time.current)
      end
    end

    def initialize(supplier)
      @supplier = supplier
    end

    def call
      ActiveRecord::Base.transaction do
        # One at a time per supplier: two vouchers at once must not both land on
        # the same invoice.
        supplier = ::Supplier.lock.find(@supplier.id)
        release_newer_than_oldest_open!(supplier)
        invoices = self.class.open_invoices_for(supplier)
        # Never close more than the supplier's own balance says is settled. What
        # the balance still holds beyond the invoices (a refund they gave back, a
        # debt older than the system) has first claim on the money.
        budget = invoices.sum(&:balance_due_cents) - supplier.ap_balance_cents
        match!(invoices, sources(supplier), budget) if invoices.any? && budget.positive?
      end
    end

    private

    # An older invoice can open up behind newer paid ones: a voucher voided, or
    # an invoice entered late. The newer ones give their money back first, so the
    # oldest is always the one that closes.
    def release_newer_than_oldest_open!(supplier)
      oldest = self.class.open_invoices_for(supplier).first
      return if oldest.nil?

      matched = ::PaymentAllocation.where(payment_type: PAYMENT_TYPES, settles_type: "VendorInvoice").select(:settles_id)
      supplier.vendor_invoices.posted.where.not(payment_status: "void").where(id: matched)
              .where("(vendor_invoices.invoice_date, vendor_invoices.created_at, vendor_invoices.id) > (?, ?, ?)",
                     oldest.invoice_date, oldest.created_at, oldest.id)
              .each { |invoice| self.class.release!(invoice) }
    end

    def match!(invoices, sources, budget)
      source = sources.shift

      invoices.each do |invoice|
        while source && budget.positive? && invoice.balance_due_cents.positive?
          cents = [source.left_cents, invoice.balance_due_cents, budget].min
          allocate!(source.payment, invoice, cents)
          source.left_cents -= cents
          budget -= cents
          source = sources.shift if source.left_cents.zero?
        end
      end
    end

    def allocate!(payment, invoice, cents)
      allocation = ::PaymentAllocation.find_or_initialize_by(company: invoice.company, payment: payment, settles: invoice)
      allocation.amount_cents = (allocation.persisted? ? allocation.amount_cents : 0) + cents
      allocation.save!
      self.class.settle!(invoice, payment, cents)
    end

    # Money given to the supplier with some of it not on anything yet, oldest first.
    def sources(supplier)
      found = voucher_sources(supplier) + credit_note_sources(supplier) + journal_entry_sources(supplier)
      used = ::PaymentAllocation.where(payment_type: PAYMENT_TYPES, payment_id: found.map { |s| s.payment.id })
                                .group(:payment_id).sum(:amount_cents)
      found.each { |s| s.left_cents -= used.fetch(s.payment.id, 0) }
      found.select { |s| s.left_cents.positive? }.sort_by { |s| [s.date, s.payment.created_at] }
    end

    def voucher_sources(supplier)
      ::Voucher.active.posting.payments
               .where(party_type: "Supplier", party_id: supplier.id, purpose: ::Voucher::SETTLEMENT,
                      expense_category_id: nil, income_category_id: nil)
               .map { |v| Source.new(v, v.voucher_date, v.amount_cents) }
    end

    def credit_note_sources(supplier)
      ::VendorCreditNote.confirmed.where(supplier_id: supplier.id, vendor_invoice_id: nil)
                        .map { |n| Source.new(n, n.credit_note_date, n.total_cents) }
    end

    def journal_entry_sources(supplier)
      return [] if supplier.treasury_id.blank?

      ::TreasuryTransaction.where(treasury_id: supplier.treasury_id, kind: "journal_entry", source_record_type: "JournalEntry")
                           .includes(:source_record).group_by(&:source_record)
                           .filter_map { |entry, rows| Source.new(entry, entry.date, -rows.sum(&:amount_cents)) if entry }
    end
  end
end
