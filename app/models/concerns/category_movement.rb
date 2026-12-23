# frozen_string_literal: true

# Everything charged to a category on one side of the books: the records
# (Expense or Income) and the vouchers paid straight to a category, which are
# their own record. Read only, and shaped like the records themselves, so a list,
# a filter or a total reads both without knowing which is which.
#
#   ExpenseMovement.on_date_range(from, to).for_location(id).sum(:amount_cents)
#
# `voucher_id` is set on the rows that are vouchers; `source` is the real row.
# Voided vouchers are never here: they cost nothing.
#
# `outstanding_cents` is what is still to pay or collect on the row. A voucher is
# the payment itself, and a row the system wrote from another document follows
# that document, so neither has any. `as_of(date)` counts only what was paid by
# that date, which is what closing a past month needs; `open_cents` is always
# what is left today.
#
# Not read from the journal on purpose. Records older than the journal have no
# entry, so a category's history would change.
module CategoryMovement
  extend ActiveSupport::Concern

  # What both tables can answer. A record's other columns are on `source`.
  SHARED = %w[id company_id user_id treasury_id location_id party_type party_id amount_cents created_at updated_at].freeze

  included do
    include AmountSearchable

    belongs_to :company
    belongs_to :user
    belongs_to :treasury, optional: true
    belongs_to :location, optional: true
    belongs_to :voucher, optional: true
    belongs_to :party, polymorphic: true, optional: true

    scope :for_location, ->(location_id) {
      location_id == JournalEntry::COMPANY_WIDE ? where(location_id: nil) : where(location_id: location_id)
    }
  end

  class_methods do
    # `table`, `date` and `category` are the record's own names, kept so that
    # every query written against the record still reads the same.
    def combines(record, date:, category:)
      table = record.table_name
      self.table_name = table
      define_singleton_method(:record_class) { record }
      belongs_to category.to_s.delete_suffix("_id").to_sym, optional: true
      define_singleton_method(:category_column) { category }
      define_singleton_method(:date_column) { date }

      default_scope do
        rows = from(Arel.sql(rows_sql))
        Current.company.present? ? rows.where(company_id: Current.company.id) : rows
      end
      scope :as_of, ->(day) { from(Arel.sql(rows_sql(paid_by: day))) }
      scope :on_date_range, ->(start_date, end_date) { where(date => start_date..end_date) }
      scope :unpaid, -> { where("#{table}.outstanding_cents > 0") }
    end

    def rows_sql(paid_by: nil)
      table = record_class.table_name
      date = date_column
      category = category_column
      <<~SQL.squish
        (SELECT #{SHARED.join(", ")}, #{date}, #{category}, description, reference_number, is_auto_generated,
                NULL::uuid AS voucher_id, #{outstanding_sql(paid_by)} AS outstanding_cents,
                #{outstanding_sql} AS open_cents
           FROM #{table}
         UNION ALL
         SELECT #{SHARED.join(", ")}, voucher_date, #{category}, notes, number, FALSE, id, 0::bigint, 0::bigint
           FROM vouchers
          WHERE voided_at IS NULL AND #{category} IS NOT NULL) AS #{table}
      SQL
    end

    # The same figure as VoucherSettleable#outstanding_cents, for a whole list.
    # An expense written by the old supplier payments moved its own cash and
    # never had a voucher (Expense#ledger_owned_elsewhere?): it is paid.
    def outstanding_sql(paid_by = nil)
      record = record_class
      table = record.table_name
      by_then = paid_by && <<~SQL.squish
        AND NOT EXISTS (SELECT 1 FROM vouchers later
                         WHERE paid.payment_type = 'Voucher' AND later.id = paid.payment_id
                           AND later.voucher_date > #{connection.quote(paid_by.to_date.iso8601)}::date)
      SQL
      <<~SQL.squish
        CASE WHEN #{table}.is_auto_generated OR #{table}.source_record_type = 'VendorInvoicePayment' THEN 0::bigint
             ELSE GREATEST(#{table}.amount_cents - COALESCE((
               SELECT SUM(paid.amount_cents) FROM payment_allocations paid
                WHERE paid.settles_type = '#{record.name}' AND paid.settles_id = #{table}.id #{by_then}), 0), 0)::bigint
        END
      SQL
    end

    # Free-text search for the lists: the description, the category's name or
    # the amount.
    def search_text(term)
      term = term.to_s.strip
      return all if term.blank?

      like = "%#{sanitize_sql_like(term)}%"
      categories = reflect_on_association(category_column.to_s.delete_suffix("_id")).klass
      where("#{table_name}.description ILIKE ?", like)
        .or(where(category_column => categories.where("#{categories.table_name}.name ILIKE ?", like).select(:id)))
        .or(with_amount(term))
    end
  end

  def readonly? = true

  def voucher? = voucher_id.present?

  # nil for a row the system wrote: it is paid through its own document.
  def payment_status
    return if is_auto_generated?
    return :paid unless outstanding_cents.positive?

    outstanding_cents < amount_cents ? :partly_paid : :unpaid
  end

  # A record naming a treasury was paid in full from it, so a part still open
  # there is put right by editing the record. With nothing paid at all, its
  # voucher was voided and a new one can pay it (VoucherSettleable#stranded?).
  def settleable_by_voucher? = open_cents.positive? && (treasury_id.nil? || nothing_paid?)

  def nothing_paid? = open_cents.positive? && open_cents == amount_cents

  # The treasury the money moved through: none, when no money moved.
  def paying_treasury = nothing_paid? ? nil : treasury

  # Paid after the date the list is read at.
  def paid_later_cents = outstanding_cents - open_cents

  def source = voucher? ? voucher : self.class.record_class.find(id)
end
