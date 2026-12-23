# frozen_string_literal: true

module Accounting
  # The names that differ between expense categories and income categories, so
  # the pages and services that treat both alike are written once.
  class CategorySide
    attr_reader :kind

    def self.of(category_class) = new(category_class.name == "ExpenseCategory" ? :expense : :income)

    def initialize(kind)
      @kind = kind.to_sym
    end

    def expense? = kind == :expense
    def category_class = expense? ? ExpenseCategory : IncomeCategory
    def record_class = expense? ? Expense : Income
    # The records and the vouchers paid straight to a category together.
    def movements = expense? ? ExpenseMovement : IncomeMovement
    def date_column = expense? ? :expense_date : :income_date
    def category_key = expense? ? :expense_category_id : :income_category_id
  end
end
