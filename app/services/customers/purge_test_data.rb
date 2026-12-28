# frozen_string_literal: true

module Customers
  # Removes a customer that only ever held test data, together with everything
  # hanging off it, as if it had never been entered.
  #
  # A plain destroy is not enough and is refused anyway (invoices and tickets
  # restrict it). Money and stock moved when the test invoices were confirmed,
  # so each invoice / credit note is unwound first:
  #
  #   treasury   — every treasury transaction sourced from the document is
  #                taken back off its treasury's balance, later rows' running
  #                balance_after is shifted to match, then the row is deleted
  #   stock      — every stock adjustment sourced from the document is put back
  #                on the location's on-hand (and its batches topped back up to
  #                hold max(0, balance)), later rows' balance_after is shifted,
  #                then the row is deleted
  #   journal    — the document's journal entries and lines are deleted
  #
  # Then the records go: lines, documents, tickets (comments, images), activities,
  # addresses, loyalty rows, notifications naming any of them, the lead the
  # customer came from (with its activities) and the customer. Audit rows are
  # kept on purpose as the trail that this happened.
  #
  # Anything this does not know how to unwind — vouchers / incomes / expenses
  # naming the customer, payment allocations on its documents, POS orders,
  # self-order requests — stops the purge with a reason instead of guessing.
  #
  # The whole purge runs in one transaction. A dry run executes every step and
  # rolls back, so the report it prints is exactly what an apply would do.
  # Attachment files are removed from storage only after an apply commits.
  #
  #   Customers::PurgeTestData.new(customer, apply: false).call  # => Result
  class PurgeTestData
    class Refused < StandardError; end

    Result = Struct.new(:customer_label, :log, :applied, keyword_init: true)

    def initialize(customer, apply: false, keep_lead: false)
      @customer = customer
      @apply = apply
      @keep_lead = keep_lead
      @log = []
      @blobs = []
    end

    def call
      Current.company = Company.find(@customer.company_id)
      refuse_unknown_links!

      ActiveRecord::Base.transaction do
        documents.each { |doc| unwind_document!(doc) }
        delete_records!
        raise ActiveRecord::Rollback unless @apply
      end

      purge_blobs! if @apply
      Result.new(customer_label: label, log: @log, applied: @apply)
    end

    private

    def label
      "#{@customer.name} (#{@customer.phone}) — #{Current.company.name}"
    end

    def invoices = @invoices ||= CustomerInvoice.unscoped.where(customer_id: @customer.id).to_a
    def credit_notes = @credit_notes ||= CreditNote.unscoped.where(customer_id: @customer.id).to_a
    def documents = invoices + credit_notes
    def tickets = @tickets ||= Ticket.unscoped.where(customer_id: @customer.id).to_a

    def leads
      @leads ||= begin
        ids = [@customer.originating_lead_id].compact
        Lead.unscoped.where(id: ids).or(Lead.unscoped.where(customer_id: @customer.id)).to_a
      end
    end

    def refuse_unknown_links!
      reasons = []
      %w[Voucher Income Expense].each do |model|
        n = model.constantize.unscoped.where(party_type: "Customer", party_id: @customer.id).count
        reasons << "#{n} #{model.downcase}(s) name this customer as party" if n.positive?
      end
      allocations = PaymentAllocation.unscoped.where(settles_type: "CustomerInvoice", settles_id: invoices.map(&:id))
                                     .or(PaymentAllocation.unscoped.where(settles_type: "CreditNote", settles_id: credit_notes.map(&:id)))
      reasons << "#{allocations.count} payment allocation(s) settle its documents" if allocations.exists?
      orders = Order.unscoped.where(customer_id: @customer.id).count
      reasons << "#{orders} POS order(s) belong to it" if orders.positive?
      requests = OnlineOrderRequest.unscoped.where(customer_id: @customer.id).count
      reasons << "#{requests} self-order request(s) belong to it" if requests.positive?
      raise Refused, "Not purging #{label}: #{reasons.join('; ')}" if reasons.any?
    end

    # ── Unwinding a document ────────────────────────────────────────────

    def unwind_document!(doc)
      number = doc.try(:invoice_number) || doc.try(:credit_note_number) || doc.id
      say "#{doc.class.name} #{number} (#{doc.status}/#{doc.try(:payment_status)}, total #{cents(doc.total_cents)})"

      TreasuryTransaction.unscoped.where(source_record_type: doc.class.name, source_record_id: doc.id)
                         .order(:created_at).each { |txn| reverse_treasury_transaction!(txn) }
      StockAdjustment.unscoped.where(source_type: doc.class.name, source_id: doc.id)
                     .order(:created_at).each { |adj| reverse_stock_adjustment!(adj) }
      JournalEntry.unscoped.where(source_record_type: doc.class.name, source_record_id: doc.id).find_each do |entry|
        say "  delete journal entry #{entry.entry_number} (#{entry.lines.size} lines)"
        entry.destroy!
      end
    end

    def reverse_treasury_transaction!(txn)
      treasury = Treasury.unscoped.find(txn.treasury_id)
      treasury.with_lock do
        before = treasury.balance_cents
        treasury.apply_balance_delta!(-txn.amount_cents)
        later = TreasuryTransaction.unscoped.where(treasury_id: treasury.id).where("created_at > ?", txn.created_at)
        shifted = later.update_all(["balance_after_cents = balance_after_cents - ?", txn.amount_cents])
        say "  treasury #{treasury.name}: #{cents(before)} → #{cents(treasury.balance_cents)} " \
            "(undo #{cents(txn.amount_cents)}; #{shifted} later row(s) re-balanced)"
      end
      txn.delete
    end

    def reverse_stock_adjustment!(adj)
      ingredient = Ingredient.unscoped.find(adj.ingredient_id)
      delta = -adj.quantity_delta.to_d
      later = StockAdjustment.unscoped.where(ingredient_id: adj.ingredient_id, location_id: adj.location_id)
                             .where("created_at > ?", adj.created_at)
      shifted = later.update_all(["balance_after = balance_after + ?", delta])

      if adj.location_id
        il = IngredientLocation.find_by!(ingredient_id: adj.ingredient_id, location_id: adj.location_id)
        before = il.quantity_on_hand.to_d
        il.update!(quantity_on_hand: before + delta)
        refill = refill_batches!(ingredient, adj.location_id, il.quantity_on_hand.to_d)
        say "  stock #{ingredient.name}: #{qty(before)} → #{qty(il.quantity_on_hand)} " \
            "(undo #{qty(adj.quantity_delta)}; #{shifted} later row(s) re-balanced#{"; #{qty(refill)} put back into batches" if refill.positive?})"
      else
        before = ingredient.quantity_on_hand.to_d
        ingredient.update_columns(quantity_on_hand: before + delta)
        say "  stock #{ingredient.name} (no location): #{qty(before)} → #{qty(before + delta)}"
      end
      adj.delete
    end

    # Batches must hold max(0, balance) (Inventory::BatchLedger). The sale's draw
    # was not recorded per batch, so the shortfall goes back into drawn-down
    # batches newest-first — the reverse of the oldest-first draw.
    def refill_batches!(ingredient, location_id, balance)
      batches = StockBatch.where(ingredient_id: ingredient.id, location_id: location_id)
      shortfall = [balance, 0].max - batches.sum(:quantity_remaining).to_d
      return 0.to_d unless shortfall.positive?

      put_back = 0.to_d
      batches.order(received_on: :desc, created_at: :desc).each do |batch|
        room = batch.quantity_received.to_d - batch.deficit_covered.to_d - batch.quantity_remaining.to_d
        next unless room.positive?

        take = [room, shortfall - put_back].min
        batch.update!(quantity_remaining: batch.quantity_remaining.to_d + take)
        put_back += take
        break if put_back >= shortfall
      end
      say "  WARNING: #{qty(shortfall - put_back)} of #{ingredient.name} could not be put back into a batch" if put_back < shortfall
      put_back
    end

    # ── Deleting ────────────────────────────────────────────────────────

    def delete_records!
      ids_mentioned = [@customer.id, *documents.map(&:id), *tickets.map(&:id), *leads.map(&:id)]

      tickets.each do |ticket|
        collect_blobs(ticket, :images)
        ticket.comments.each { |c| collect_blobs(c, :images) }
        say "delete ticket #{ticket.try(:number) || ticket.id} with #{ticket.comments.size} comment(s)"
        CustomerActivity.unscoped.where(ticket_id: ticket.id).update_all(ticket_id: nil)
        ticket.comments.each(&:delete)
        ticket.delete
      end

      credit_notes.each do |cn|
        say "delete credit note #{cn.try(:credit_note_number) || cn.id} with #{cn.credit_note_lines.size} line(s)"
        cn.credit_note_lines.each(&:delete)
        CreditNoteBundle.where(credit_note_id: cn.id).delete_all
        cn.delete
      end
      invoices.each do |inv|
        collect_blobs(inv, :payment_proof_image, :waybill_image)
        say "delete invoice #{inv.invoice_number} with #{inv.customer_invoice_lines.size} line(s)"
        inv.customer_invoice_lines.each(&:delete)
        CustomerInvoiceBundle.where(customer_invoice_id: inv.id).delete_all
        CustomerInvoicePayment.where(customer_invoice_id: inv.id).delete_all
        inv.delete
      end
      count("customer activities", CustomerActivity.unscoped.where(customer_id: @customer.id).delete_all)
      count("addresses", CustomerAddress.unscoped.where(customer_id: @customer.id).delete_all)
      count("loyalty rows", LoyaltyTransaction.unscoped.where(customer_id: @customer.id).delete_all)
      count("customer treasuries", delete_customer_treasuries!)
      count("notifications", delete_notifications!(ids_mentioned))

      Lead.unscoped.where(customer_id: @customer.id).update_all(customer_id: nil)
      if @keep_lead
        say "kept #{leads.size} lead(s) (unlinked from the customer)"
      else
        leads.each do |lead|
          n = LeadActivity.unscoped.where(lead_id: lead.id).delete_all
          say "delete lead #{lead.name} with #{n} activit(y/ies)"
          lead.delete
        end
      end

      @customer.delete
      say "delete customer #{@customer.name}"
    end

    # An AR ledger with no money left on it after the unwind; one still holding
    # anything means a payment this purge did not unwind, so stop.
    def delete_customer_treasuries!
      ids = Treasury.unscoped.where(customer_id: @customer.id).pluck(:id) | [@customer.treasury_id].compact
      @customer.update_columns(treasury_id: nil) if @customer.treasury_id
      Treasury.unscoped.where(id: ids).each do |t|
        if t.reload.balance_cents != 0 || TreasuryTransaction.unscoped.where(treasury_id: t.id).exists?
          raise Refused, "Treasury #{t.name} still holds #{cents(t.balance_cents)} or transactions after the unwind"
        end
        t.delete
      end
      ids.size
    end

    def delete_notifications!(ids)
      conds = ids.map { "params::text LIKE ?" }.join(" OR ")
      Notification.unscoped.where(company_id: Current.company.id)
                  .where(conds, *ids.map { |id| "%#{id}%" }).delete_all
    end

    def collect_blobs(record, *names)
      names.each do |name|
        attached = record.public_send(name)
        attachments = attached.respond_to?(:attachments) ? attached.attachments : [attached.attachment].compact
        attachments.each do |a|
          @blobs << a.blob
          a.delete
        end
      end
    end

    def purge_blobs!
      @blobs.each do |blob|
        blob.purge
      rescue StandardError => e
        say "WARNING: could not remove file #{blob.filename} (#{blob.key}): #{e.message}"
      end
      say "removed #{@blobs.size} attachment file(s) from storage" if @blobs.any?
    end

    def count(what, n) = say("delete #{n} #{what}")
    def say(line) = @log << line
    def cents(value) = format("%.2f", value.to_i / 100.0)
    def qty(value) = value.to_d.to_s("F")
  end
end
