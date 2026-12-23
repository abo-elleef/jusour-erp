# frozen_string_literal: true

module Accounting
  # From the Unpaid tab's total to the balance of the account behind it: 2300
  # for expenses, 1170 for incomes. Each line is one reason the two differ, with
  # the records or vouchers that cause it, so a month can be closed on figures
  # that agree. Whatever no line explains is shown as `other`, never absorbed.
  #
  # Every amount is what is still owed, as of one date: positive raises it.
  class UnpaidReconciliationService
    Line = Struct.new(:key, :cents, :sources, keyword_init: true)

    attr_reader :account

    def initialize(movements, as_of:)
      @movements = movements
      @record_class = movements.record_class
      @as_of = as_of
      @account = @record_class == ::Expense ? SystemAccount::ACCRUED_EXPENSES : SystemAccount::OTHER_RECEIVABLES
    end

    def list_cents
      @list_cents ||= unpaid.sum(:outstanding_cents).to_i
    end

    def ledger_cents
      @ledger_cents ||= owed(pool_lines)
    end

    # Only the reasons that apply.
    def lines
      @lines ||= begin
        named = [on_party_accounts, on_account, paid_early, old_payments, manual_entries]
        other = ledger_cents - list_cents - named.sum(&:cents)
        [*named, Line.new(key: :other, cents: other, sources: [])].reject { |line| line.cents.zero? }
      end
    end

    private

    # Booked on the supplier's, customer's or employee's own account instead.
    def on_party_accounts
      rows = unpaid.where.not(party_type: nil).reject { |row| pooled_ids.include?(row.id) }
      Line.new(key: :party_accounts, cents: -rows.sum(&:outstanding_cents), sources: rows.map(&:source))
    end

    # Money paid or received on a voucher that names no record.
    def on_account
      moved = pool_lines.where(journal_entries: { source_record_type: "Voucher" })
                        .group("journal_entries.source_record_id").sum("debit_cents - credit_cents")
                        .transform_values { |cents| cents * -owed_sign }
      settled = pooled_allocations.reject(&:backfilled).group_by(&:voucher_id).transform_values { |list| list.sum(&:cents) }
      left = moved.to_h { |id, cents| [id, cents - settled.fetch(id, 0)] }.reject { |_, cents| cents.zero? }
      Line.new(key: :on_account, cents: -left.values.sum,
               sources: ::Voucher.where(id: left.keys).order(:voucher_date).to_a)
    end

    # Paid by the date, for a record dated after it.
    def paid_early
      early = pooled_allocations.reject(&:backfilled).select { |a| a.record_date > @as_of }
      Line.new(key: :paid_early, cents: -early.sum(&:cents), sources: records(early))
    end

    # Paid before vouchers existed: the voucher added later posted nothing, so
    # once the record is edited its entry has no payment against it.
    def old_payments
      old = pooled_allocations.select { |a| a.backfilled && a.record_date <= @as_of }
      Line.new(key: :old_payments, cents: old.sum(&:cents), sources: records(old))
    end

    def manual_entries
      Line.new(key: :manual_entries, sources: [],
               cents: owed(pool_lines.where(journal_entries: { source_record_type: nil })))
    end

    Allocation = Struct.new(:voucher_id, :record_id, :cents, :backfilled, :record_date)

    # Payments made by the date against records booked on the shared account.
    def pooled_allocations
      @pooled_allocations ||= begin
        rows = ::PaymentAllocation
               .where(settles_type: @record_class.name, payment_type: "Voucher", settles_id: pooled_ids.to_a)
               .joins("JOIN vouchers ON vouchers.id = payment_allocations.payment_id")
               .where("vouchers.voucher_date <= ?", @as_of)
               .pluck(:payment_id, :settles_id, :amount_cents, Arel.sql("vouchers.backfilled_at IS NOT NULL"))
        dates = @record_class.where(id: rows.map(&:second)).pluck(:id, @movements.date_column).to_h
        rows.map { |row| Allocation.new(*row, dates.fetch(row.second)) }
      end
    end

    def pooled_ids
      @pooled_ids ||= account_lines.where(journal_entries: { source_record_type: @record_class.name })
                                   .distinct.pluck("journal_entries.source_record_id").to_set
    end

    def records(allocations) = @record_class.where(id: allocations.map(&:record_id)).order(@movements.date_column).to_a

    def unpaid = @movements.as_of(@as_of).on_date_range(nil, @as_of).unpaid

    def pool_lines = account_lines.where(journal_entries: { date: ..@as_of })

    def account_lines
      ::JournalEntryLine.joins(:journal_entry)
                        .where(account_code: @account.code, journal_entries: { company_id: ::Current.company.id })
    end

    def owed(scope) = scope.sum("debit_cents - credit_cents").to_i * owed_sign

    # What we owe is a credit on 2300; what we are owed is a debit on 1170.
    def owed_sign = @account.normal_balance == :credit ? -1 : 1
  end
end
