# frozen_string_literal: true

module Sales
  # Everything that happened to one customer invoice, oldest first: who did it,
  # when, and what changed. Read by the invoice page's Timeline section.
  #
  # Sources, merged by time:
  #   - the invoice's own audits (status, payment, shipping, edits) and its
  #     lines' audits, grouped by request so one save is one entry;
  #   - columns that predate the audits (confirmed_at, dispatched_at,
  #     shipping_completed_at/_by, voided_at/_by) — used only when no audit
  #     covers that step, so older invoices still get a partial story (time
  #     known, person not);
  #   - vouchers that settle it, credit notes against it, and photo uploads
  #     (AuditLogEntry — attachments are not columns, so audits miss them).
  class CustomerInvoiceTimeline
    Event = Data.define(:at, :user, :kind, :data, :changes, :line_changes) do
      def initialize(at:, kind:, user: nil, data: {}, changes: {}, line_changes: [])
        super
      end
    end

    # Implied by the status/shipping step the entry is already named after.
    STEP_FIELDS = %w[status confirmed_at voided_at voided_by_id void_reason dispatched_at
                     shipping_completed_at shipping_completed_by_id].freeze
    PAYMENT_FIELDS = %w[payment_status amount_paid_cents].freeze
    IMAGE_ACTIONS = %w[payment_proof_attached waybill_attached].freeze
    STARTING_LINES_WINDOW = 5.seconds

    def initialize(invoice)
      @invoice = invoice
    end

    def events
      events = [created_event]
      events.concat(audit_events)
      events.concat(column_fallback_events(events.map(&:kind)))
      events.concat(payment_events)
      events.concat(credit_note_events)
      events.concat(image_events)
      # Stable: equal times keep insertion order (created first).
      events.each_with_index.sort_by { |event, index| [event.at, index] }.map(&:first)
    end

    private

    attr_reader :invoice

    def created_event
      Event.new(at: invoice.created_at, user: invoice.user, kind: :created,
                data: { historical: invoice.historical?, legacy_number: invoice.legacy_number })
    end

    # ── Audits ────────────────────────────────────────────────────────────────

    def audit_events
      invoice_audits = invoice.audits.includes(:user).to_a
      line_audits = invoice.associated_audits.where(auditable_type: "CustomerInvoiceLine").includes(:user).to_a
      creation_request = invoice_audits.find { |a| a.action == "create" }&.request_uuid

      (invoice_audits + line_audits)
        .reject { |a| a.action == "create" && a.auditable_type == "CustomerInvoice" }
        # Lines saved with the new invoice are its starting content, not an edit.
        .reject { |a| starting_line?(a, creation_request) }
        .group_by { |a| a.request_uuid.presence || "audit-#{a.id}" }
        .values
        .filter_map { |group| event_for(group) }
    end

    # Same request as the invoice's creation, or — outside a web request, where
    # each save gets its own request id — written within moments of it.
    def starting_line?(audit, creation_request)
      return false unless audit.auditable_type == "CustomerInvoiceLine" && audit.action == "create"

      (creation_request && audit.request_uuid == creation_request) ||
        audit.created_at <= invoice.created_at + STARTING_LINES_WINDOW
    end

    def event_for(group)
      group = group.sort_by { |a| [a.created_at, a.version.to_i] }
      invoice_audits, line_audits = group.partition { |a| a.auditable_type == "CustomerInvoice" }
      # Several saves in one request (e.g. edit then confirm): last value wins,
      # first "from" kept.
      changes = merged_changes(invoice_audits)
      user = group.filter_map(&:user).first
      at = group.first.created_at
      line_changes = line_audits.map { |a| line_change(a) }

      kind, data = classify(changes, at)
      return nil if kind.nil? && line_changes.empty?

      kind ||= :edited
      shown = kind == :edited ? changes : changes.except(*STEP_FIELDS)
      Event.new(at: at, user: user, kind: kind, data: data, changes: shown, line_changes: line_changes)
    end

    def merged_changes(audits)
      audits.each_with_object({}) do |audit, merged|
        (audit.audited_changes || {}).each do |field, value|
          from, to = value.is_a?(Array) && value.size == 2 ? value : [nil, value]
          merged[field] = merged.key?(field) ? [merged[field][0], to] : [from, to]
        end
      end.reject { |_field, (from, to)| from == to }
    end

    # [kind, data] for an invoice change set; kind nil means "nothing worth an
    # entry on its own" (lines may still make it an edit).
    def classify(changes, at)
      return [nil, {}] if changes.empty?

      if changes.key?("status")
        from, to = changes["status"]
        kind = case [from, to]
               in ["draft", "pending_payment_confirmation"] then :submitted_for_approval
               in ["pending_payment_confirmation", "confirmed"] then :payment_approved
               in ["pending_payment_confirmation", "draft"] then rejected_at?(at) ? :payment_rejected : :payments_withdrawn
               in [_, "confirmed"] then :confirmed
               in [_, "void"] then :voided
               else :status_changed
               end
        data = { from: from, to: to }
        data[:reason] = changes.dig("void_reason", 1) || invoice.void_reason if kind == :voided
        return [kind, data]
      end

      if changes.key?("shipping_status")
        to = changes["shipping_status"][1]
        kind = { "shipped" => :shipped, "shipping_completed" => :shipping_completed }.fetch(to, :shipping_updated)
        return [kind, {}]
      end

      return [:shipping_updated, {}] if changes.keys == ["shipping_tracking_number"]

      if (changes.keys - PAYMENT_FIELDS).empty?
        paid_from, paid_to = changes["amount_paid_cents"]
        # A rise is a voucher or credit note — those have their own entries.
        # A drop is one being voided, which leaves no other trace on the invoice.
        return [:payment_removed, {}] if paid_from && paid_to && paid_to.to_i < paid_from.to_i
        return [nil, {}]
      end

      [:edited, {}]
    end

    # Back to draft: rejected by an approver, or taken back by the seller, which
    # only an invoice paid by several methods allows. Its audits tell which.
    def rejected_at?(time)
      return true if payment_audits.empty?

      payment_audits.any? do |audit|
        Array(audit.audited_changes["status"]).last == CustomerInvoicePayment::REJECTED &&
          (audit.created_at - time).abs <= STARTING_LINES_WINDOW
      end
    end

    def payment_audits
      @payment_audits ||= invoice.associated_audits.where(auditable_type: "CustomerInvoicePayment", action: "update").to_a
    end

    def line_change(audit)
      changes = audit.audited_changes || {}
      value = ->(field) { changes[field].is_a?(Array) && audit.action == "update" ? changes[field] : [nil, changes[field]] }
      ingredient_id = changes["ingredient_id"].is_a?(Array) ? changes["ingredient_id"].last : changes["ingredient_id"]
      ingredient_id ||= CustomerInvoiceLine.find_by(id: audit.auditable_id)&.ingredient_id
      {
        action: audit.action.to_sym,
        product: Ingredient.unscoped.find_by(id: ingredient_id)&.name,
        quantity: value.call("quantity"),
        unit_price_cents: value.call("unit_price_cents")
      }
    end

    # ── Steps from columns, for invoices older than the audits ───────────────

    def column_fallback_events(kinds)
      events = []
      if invoice.confirmed_at && (kinds & %i[confirmed payment_approved]).empty?
        events << Event.new(at: invoice.confirmed_at, kind: :confirmed, data: { from_columns: true })
      end
      if invoice.dispatched_at && !kinds.include?(:shipped)
        events << Event.new(at: invoice.dispatched_at, kind: :shipped, data: { from_columns: true })
      end
      if invoice.shipping_completed_at && !kinds.include?(:shipping_completed)
        events << Event.new(at: invoice.shipping_completed_at, user: invoice.shipping_completed_by,
                            kind: :shipping_completed, data: { from_columns: true })
      end
      if invoice.voided_at && !kinds.include?(:voided)
        events << Event.new(at: invoice.voided_at, user: invoice.voided_by, kind: :voided,
                            data: { reason: invoice.void_reason, from_columns: true })
      end
      events
    end

    # ── Money and documents ──────────────────────────────────────────────────

    def payment_events
      voucher_events + split_payment_events
    end

    # Each payment of an invoice paid by several methods, when it was approved
    # or taken.
    def split_payment_events
      invoice.invoice_payments.received.includes(:voucher, :received_by, :sales_payment_method).map do |payment|
        Event.new(at: payment.received_at, user: payment.received_by, kind: :payment_received,
                  data: { amount_cents: payment.amount_cents, voucher: payment.voucher, method: payment.method_label })
      end
    end

    def voucher_events
      invoice.payment_allocations.where(payment_type: "Voucher").includes(payment: :user).filter_map do |allocation|
        voucher = allocation.payment
        next unless voucher

        Event.new(at: voucher.created_at, user: voucher.user, kind: :payment_received,
                  data: { amount_cents: allocation.amount_cents, voucher: voucher })
      end
    end

    def credit_note_events
      invoice.credit_notes.where.not(status: "draft").includes(:user).map do |note|
        Event.new(at: note.confirmed_at || note.created_at, user: note.user, kind: :credit_note,
                  data: { credit_note: note })
      end
    end

    def image_events
      AuditLogEntry.where(record_type: "CustomerInvoice", record_id: invoice.id, action: IMAGE_ACTIONS)
                   .includes(:user).map do |entry|
        Event.new(at: entry.created_at, user: entry.user, kind: entry.action.to_sym)
      end
    end
  end
end
