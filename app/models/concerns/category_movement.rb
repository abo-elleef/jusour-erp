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
# Not read from the journal on purpose. Records older than the journal have no
# entry, so a category's history would change.
module CategoryMovement
  extend ActiveSupport::Concern

  # What both tables can answer. A record's other columns are on `source`.
  SHARED = %w[id company_id user_id treasury_id location_id amount_cents created_at updated_at].freeze

  included do
    include AmountSearchable

    belongs_to :company
    belongs_to :user
    belongs_to :treasury, optional: true
    belongs_to :location, optional: true
    belongs_to :voucher, optional: true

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

      sql = <<~SQL.squish
        (SELECT #{SHARED.join(", ")}, #{date}, #{category}, description, reference_number, is_auto_generated,
                NULL::uuid AS voucher_id
           FROM #{table}
         UNION ALL
         SELECT #{SHARED.join(", ")}, voucher_date, #{category}, notes, number, FALSE, id
           FROM vouchers
          WHERE voided_at IS NULL AND #{category} IS NOT NULL) AS #{table}
      SQL

      default_scope do
        rows = from(Arel.sql(sql))
        Current.company.present? ? rows.where(company_id: Current.company.id) : rows
      end
      scope :on_date_range, ->(start_date, end_date) { where(date => start_date..end_date) }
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

  def source = voucher? ? voucher : self.class.record_class.find(id)
end
