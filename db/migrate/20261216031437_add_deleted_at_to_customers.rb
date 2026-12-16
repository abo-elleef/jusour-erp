# frozen_string_literal: true

# Soft delete for customers: the row and its history stay, the customer leaves
# the lists and pickers (Customer.kept) and can be restored.
class AddDeletedAtToCustomers < ActiveRecord::Migration[7.1]
  def change
    add_column :customers, :deleted_at, :datetime
    add_reference :customers, :deleted_by, type: :uuid, foreign_key: { to_table: :users }, index: true
    add_index :customers, %i[company_id deleted_at], where: "deleted_at IS NOT NULL",
      name: "index_customers_deleted_on_company"
  end
end
