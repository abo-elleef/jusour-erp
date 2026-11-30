# frozen_string_literal: true

# Why a counted line differs from the system (StockTakeItem::REASONS), plus a
# free note. Required at completion when there is a difference; older lines
# stay blank and read as "not recorded".
class AddReasonToStockTakeItems < ActiveRecord::Migration[7.1]
  def change
    add_column :stock_take_items, :reason, :string
    add_column :stock_take_items, :note, :string
  end
end
