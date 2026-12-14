# frozen_string_literal: true

module DayReview
  module Doors
    # Customer invoices and credit notes dated this day, and the cash vouchers
    # collected from customers that day. Invoiced and credited totals count
    # realized documents (confirmed or historical, as the AR ledger does); a
    # draft, a voided one or one still waiting for payment approval is not
    # revenue yet.
    class Receivables < Door
      door key: "receivables", permission: "accounting:reports", feature: :ar_credit_sales

      FILTERS = %w[invoices credit_notes pending voided back_dated].freeze
      # Entered = confirmed (a draft typed days earlier is entered when it is
      # confirmed), falling back to creation.
      INVOICE_ENTERED = "COALESCE(customer_invoices.confirmed_at, customer_invoices.created_at)"
      NOTE_ENTERED = "COALESCE(credit_notes.confirmed_at, credit_notes.created_at)"
      BACK_DATED_CAP = 500

      def figures
        invoices = dated_invoices.realized
        [
          figure(:invoiced, invoices.sum(:total_cents).to_i, :money),
          figure(:invoices, invoices.count),
          figure(:credit_notes, dated_notes.realized.sum(:total_cents).to_i, :money),
          figure(:collected, allocated_cents(%w[CustomerInvoice Customer]), :money)
        ]
      end

      def flags
        voided = rows(filter: "voided")
        pending = rows(filter: "pending")
        [
          flag(:voided_invoices, voided.count, cents: voided.sum(:total_cents).to_i, filter: "voided"),
          flag(:pending_invoices, pending.count, cents: pending.sum(:total_cents).to_i, filter: "pending"),
          flag(:back_dated_documents, back_dated_rows.size, filter: "back_dated")
        ].select { |f| f.count.positive? }
      end

      def filters = FILTERS

      def rows(filter:, sort: nil, direction: nil)
        dir = direction == "asc" ? :asc : :desc
        case filter
        when "credit_notes" then dated_notes.where.not(status: "draft").includes(:customer, :user, :location).order(created_at: dir)
        when "pending" then dated_invoices.pending_payment_confirmation.includes(:customer, :user, :location).order(created_at: dir)
        when "voided" then branch_invoices.where(status: "void", voided_at: entered_window).includes(:customer, :user, :location).order(voided_at: dir)
        # Invoices and credit notes together, newest first: a short list (what
        # one day's typing dated elsewhere), so it is built in Ruby and capped.
        when "back_dated" then back_dated_rows
        else
          column = sort == "amount" ? :total_cents : :created_at
          dated_invoices.where.not(status: "draft").includes(:customer, :user, :location).order(column => dir)
        end
      end

      def totals(filter:)
        case filter
        when "back_dated" then { cents: back_dated_rows.sum(&:total_cents) }
        when "voided", "pending" then { cents: rows(filter: filter).sum(:total_cents).to_i }
        when "credit_notes" then { cents: dated_notes.realized.sum(:total_cents).to_i }
        else { cents: dated_invoices.realized.sum(:total_cents).to_i }
        end
      end

      private

      def branch_invoices = scope_to_branches(CustomerInvoice.all)
      def dated_invoices = branch_invoices.where(invoice_date: date)
      def branch_notes = scope_to_branches(CreditNote.all)
      def dated_notes = branch_notes.where(credit_note_date: date)

      def back_dated_rows
        @back_dated_rows ||= begin
          invoices = back_dated(branch_invoices.where.not(status: "draft"), :invoice_date, INVOICE_ENTERED)
          notes = back_dated(branch_notes.where.not(status: "draft"), :credit_note_date, NOTE_ENTERED)
          (invoices.includes(:customer, :user).limit(BACK_DATED_CAP).to_a +
           notes.includes(:customer, :user).limit(BACK_DATED_CAP).to_a)
            .sort_by { |doc| -(doc.confirmed_at || doc.created_at).to_f }
            .first(BACK_DATED_CAP)
        end
      end
    end
  end
end
