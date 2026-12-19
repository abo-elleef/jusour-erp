# frozen_string_literal: true

# Incomes, and vouchers received straight into an income category. See
# CategoryMovement.
class IncomeMovement < ApplicationRecord
  include CategoryMovement

  combines Income, date: :income_date, category: :income_category_id

  def self.ransackable_attributes(_auth_object = nil)
    %w[description income_date amount_cents is_auto_generated income_category_id treasury_id location_id]
  end

  def self.ransackable_associations(_auth_object = nil)
    %w[income_category user treasury location]
  end
end
