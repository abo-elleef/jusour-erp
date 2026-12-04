# frozen_string_literal: true

# The food cost % a branch aims for: recipe cost ÷ sales, net of promos. The
# Food cost report measures every item against it. 30% is the usual
# starting point for a casual restaurant; each branch can change it.
class AddFoodCostTargetPctToLocations < ActiveRecord::Migration[7.1]
  def change
    add_column :locations, :food_cost_target_pct, :decimal, precision: 5, scale: 2, default: "30.0", null: false
  end
end
