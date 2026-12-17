# frozen_string_literal: true

# Some companies want a transfer to move exactly what was requested: nobody on
# the sending or receiving side may change an item, unit or quantity. Off by
# default, which keeps partial, extra and short quantities allowed.
class AddExactStockTransfersToCompanies < ActiveRecord::Migration[7.1]
  def change
    add_column :companies, :exact_stock_transfers, :boolean, default: false, null: false
  end
end
