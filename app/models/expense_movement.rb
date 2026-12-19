# frozen_string_literal: true

# Expenses, and vouchers paid straight to an expense category. See
# CategoryMovement.
class ExpenseMovement < ApplicationRecord
  include CategoryMovement

  combines Expense, date: :expense_date, category: :expense_category_id

  def self.ransackable_attributes(_auth_object = nil)
    %w[description expense_date amount_cents is_auto_generated expense_category_id treasury_id location_id]
  end

  def self.ransackable_associations(_auth_object = nil)
    %w[expense_category user treasury location]
  end
end
