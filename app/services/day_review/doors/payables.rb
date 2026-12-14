# frozen_string_literal: true

module DayReview
  module Doors
    # Supplier invoices and credit notes dated this day (their invoice / note
    # date), and the cash vouchers paid to suppliers that day. Purchased and
    # credited totals count posted invoices and confirmed notes only.
    class Payables < Door
      door key: "payables", permission: "accounting:reports"

      FILTERS = %w[invoices credit_notes drafts voided back_dated].freeze
      BACK_DATED_CAP = 500

      def figures
        invoices = dated_invoices.posted.where.not(payment_status: "void")
        [
          figure(:purchased, invoices.sum(:total_cents).to_i, :money),
          figure(:invoices, invoices.count),
          figure(:credit_notes, dated_notes.confirmed.sum(:total_cents).to_i, :money),
          figure(:paid, allocated_cents(%w[VendorInvoice Supplier]), :money)
        ]
      end

      def flags
        voided = rows(filter: "voided")
        drafts = rows(filter: "drafts")
        [
          flag(:voided_vendor_notes, voided.count, cents: voided.sum(:total_cents).to_i, filter: "voided"),
          flag(:draft_vendor_invoices, drafts.count, cents: drafts.sum(:total_cents).to_i, filter: "drafts"),
          flag(:back_dated_documents, back_dated_rows.size, filter: "back_dated")
        ].select { |f| f.count.positive? }
      end

      def filters = FILTERS

      def rows(filter:, sort: nil, direction: nil)
        dir = direction == "asc" ? :asc : :desc
        case filter
        when "credit_notes" then dated_notes.where.not(status: "draft").includes(:supplier, :user, :location).order(created_at: dir)
        when "drafts" then dated_invoices.drafts.includes(:supplier, :user, :location).order(created_at: dir)
        when "voided" then branch_notes.where(status: "void", voided_at: entered_window).includes(:supplier, :user, :location).order(voided_at: dir)
        when "back_dated" then back_dated_rows
        else
          column = sort == "amount" ? :total_cents : :created_at
          dated_invoices.posted.includes(:supplier, :user, :location).order(column => dir)
        end
      end

      def totals(filter:)
        case filter
        when "back_dated" then { cents: back_dated_rows.sum(&:total_cents) }
        when "credit_notes" then { cents: dated_notes.confirmed.sum(:total_cents).to_i }
        when "drafts", "voided" then { cents: rows(filter: filter).sum(:total_cents).to_i }
        else { cents: dated_invoices.posted.where.not(payment_status: "void").sum(:total_cents).to_i }
        end
      end

      private

      def branch_invoices = scope_to_branches(VendorInvoice.all)
      def dated_invoices = branch_invoices.where(invoice_date: date)
      def branch_notes = scope_to_branches(VendorCreditNote.all)
      def dated_notes = branch_notes.where(credit_note_date: date)

      def back_dated_rows
        @back_dated_rows ||= begin
          invoices = back_dated(branch_invoices.posted, :invoice_date, "vendor_invoices.created_at")
          notes = back_dated(branch_notes.where.not(status: "draft"), :credit_note_date, "vendor_credit_notes.created_at")
          (invoices.includes(:supplier, :user).limit(BACK_DATED_CAP).to_a +
           notes.includes(:supplier, :user).limit(BACK_DATED_CAP).to_a)
            .sort_by { |doc| -doc.created_at.to_f }
            .first(BACK_DATED_CAP)
        end
      end
    end
  end
end
