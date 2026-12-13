# frozen_string_literal: true

# Some companies move stock between their own locations with no one on the
# other end to confirm it: a transfer is done the moment it is recorded. When
# this is on, saving a transfer sends and receives it in the same step.
class AddDirectStockTransfersToCompanies < ActiveRecord::Migration[7.1]
  def change
    add_column :companies, :direct_stock_transfers, :boolean, default: false, null: false
  end
end
