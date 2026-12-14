# frozen_string_literal: true

module Accounting
  # Statement of account for one customer over a date range: what they owed at
  # the start, every movement on their AR treasury in between, and what they owe
  # at the end. The customer-side mirror of SupplierStatementService.
  #
  # Reads every row on the AR treasury (invoices, receipts, credit notes,
  # opening balances, corrections), so the closing balance ties to
  # Customer#ar_balance_cents. A negative balance is credit we owe the customer.
  #
  # The running balance is recomputed here in date order rather than read from
  # balance_after_cents, which follows insertion order and goes out of sequence
  # as soon as anything is backdated.
  class CustomerStatementService
    Row = Data.define(:transaction, :occurred_on, :kind, :source, :description,
                      :increase_cents, :decrease_cents, :balance_cents)

    Result = Data.define(:start_date, :end_date, :opening_balance_cents, :rows,
                         :total_increase_cents, :total_decrease_cents, :closing_balance_cents)

    # Sources the statement links to. Older rows can point at a class that no
    # longer exists (the legacy CustomerPayment), so only these are loaded.
    LINKED_SOURCES = %w[CustomerInvoice CreditNote Voucher JournalEntry].freeze

    def initialize(customer, start_date:, end_date:)
      @customer = customer
      @start_date = start_date
      @end_date = end_date
    end

    def call
      treasury = @customer.ar_treasury
      return empty_result if treasury.nil?

      transactions = treasury.treasury_transactions
      opening = treasury.opening_balance_cents.to_i +
        transactions.where(occurred_on: ...@start_date).sum(:amount_cents)

      in_range = transactions
        .where(occurred_on: @start_date..@end_date)
        .order(:occurred_on, :created_at, :id)
        .to_a
      sources = load_sources(in_range)

      running = opening
      rows = in_range.map do |txn|
        running += txn.amount_cents
        Row.new(
          transaction: txn,
          occurred_on: txn.occurred_on,
          kind: txn.kind,
          source: sources[[txn.source_record_type, txn.source_record_id]],
          description: txn.description,
          increase_cents: txn.amount_cents.positive? ? txn.amount_cents : 0,
          decrease_cents: txn.amount_cents.negative? ? -txn.amount_cents : 0,
          balance_cents: running
        )
      end

      Result.new(
        start_date: @start_date,
        end_date: @end_date,
        opening_balance_cents: opening,
        rows: rows,
        total_increase_cents: rows.sum(&:increase_cents),
        total_decrease_cents: rows.sum(&:decrease_cents),
        closing_balance_cents: running
      )
    end

    private

    # One query per source type, keyed by [type, id].
    def load_sources(transactions)
      transactions
        .select { |txn| LINKED_SOURCES.include?(txn.source_record_type) && txn.source_record_id }
        .group_by(&:source_record_type)
        .each_with_object({}) do |(type, txns), found|
          type.constantize.where(id: txns.map(&:source_record_id).uniq).each do |record|
            found[[type, record.id]] = record
          end
        end
    end

    def empty_result
      Result.new(
        start_date: @start_date,
        end_date: @end_date,
        opening_balance_cents: 0,
        rows: [],
        total_increase_cents: 0,
        total_decrease_cents: 0,
        closing_balance_cents: 0
      )
    end
  end
end
