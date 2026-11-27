# frozen_string_literal: true

# What booked a stock movement (an order, a sales invoice, a production run…),
# so the adjustments log can link each reason to its document. Transfers,
# vendor invoices (via the batch) and vendor credit notes keep their own
# columns.
class AddSourceToStockAdjustments < ActiveRecord::Migration[7.1]
  def change
    add_column :stock_adjustments, :source_type, :string
    add_column :stock_adjustments, :source_id, :uuid
    add_index :stock_adjustments, %i[source_type source_id]
  end
end
