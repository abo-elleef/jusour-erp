# frozen_string_literal: true

# Step 2 of moving ingredient cost to a running weighted average. The average
# is kept beside the typed cost (cost_per_unit_cents) and read by nothing yet:
# receipts start moving it in step 3, and it replaces the typed cost only at
# the switch-over (step 6), after a preview.
class AddRunningAverageCostToIngredients < ActiveRecord::Migration[7.1]
  def change
    add_column :ingredients, :average_cost_cents, :decimal, precision: 24, scale: 10
    add_column :ingredients, :average_cost_at, :datetime
  end
end
