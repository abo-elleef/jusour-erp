# frozen_string_literal: true

# A duplicate customer merged into another (Customers::Merge) is kept, not
# deleted — like a retired staff member — and points at the customer that took
# over its invoices, phones and history.
class AddMergedIntoToCustomers < ActiveRecord::Migration[7.1]
  def change
    add_reference :customers, :merged_into, type: :uuid, foreign_key: { to_table: :customers }, index: true
    add_reference :customers, :merged_by, type: :uuid, foreign_key: { to_table: :users }, index: false
    add_column :customers, :merged_at, :datetime
  end
end
