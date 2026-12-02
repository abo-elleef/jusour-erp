# frozen_string_literal: true

# A batch that arrives while its location's balance is negative now pays that
# deficit back first: quantity_received stays the full amount, quantity_remaining
# holds only what is left, and deficit_covered records the part that went to the
# deficit. Without it, "received minus remaining" can no longer tell a batch that
# was drawn from apart from one that only covered stock already sold, which the
# manufacturing-run undo and the stock-take line correction both need to know.
class AddDeficitCoveredToStockBatches < ActiveRecord::Migration[7.1]
  def change
    add_column :stock_batches, :deficit_covered, :decimal, precision: 15, scale: 3, default: 0, null: false
  end
end
