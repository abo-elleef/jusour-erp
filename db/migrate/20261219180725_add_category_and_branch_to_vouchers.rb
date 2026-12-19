# frozen_string_literal: true

# A voucher can pay an expense category, or receive into an income category,
# directly. The branch is the one its entry is booked on.
class AddCategoryAndBranchToVouchers < ActiveRecord::Migration[7.1]
  def change
    add_reference :vouchers, :expense_category, type: :uuid, foreign_key: true
    add_reference :vouchers, :income_category, type: :uuid, foreign_key: true
    add_reference :vouchers, :location, type: :uuid, foreign_key: true
  end
end
