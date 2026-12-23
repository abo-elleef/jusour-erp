# frozen_string_literal: true

# Lets a list's search box find a row by its amount, typed the way it is read:
# "1500", "1,500.50" or "١٥٠٠٫٥٠".
module AmountSearchable
  extend ActiveSupport::Concern

  # No leading zeros, so a document number such as "00002" is not read as 2.
  # The length cap keeps a phone number or a code from overflowing the column.
  AMOUNT = /\A(?:0|[1-9]\d{0,11}|[1-9]\d{0,2}(?:,\d{3}){1,3})(?:\.\d{1,2})?\z/

  class_methods do
    # The rows whose amount is `term`; none when it is not an amount. A whole
    # number also finds the same amount with piastres: 1500 finds 1,500.50.
    def with_amount(term)
      text = term.to_s.tr("٠١٢٣٤٥٦٧٨٩۰۱۲۳۴۵۶۷۸۹٫٬", "01234567890123456789.,").strip
      return none unless text.match?(AMOUNT)

      cents = (text.delete(",").to_d * 100).to_i
      where(amount_cents: text.include?(".") ? cents : cents..(cents + 99))
    end
  end
end
