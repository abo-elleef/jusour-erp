# frozen_string_literal: true

# Records how a stock take's lines were chosen, so the index and show pages can
# say "hand-picked" or "with stock only" instead of looking like a full count.
class AddScopeFlagsToStockTakes < ActiveRecord::Migration[7.1]
  def change
    add_column :stock_takes, :items_hand_picked, :boolean, default: false, null: false
    add_column :stock_takes, :with_stock_only, :boolean, default: false, null: false
  end
end
