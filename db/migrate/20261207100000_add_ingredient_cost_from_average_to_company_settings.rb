# frozen_string_literal: true

# Step 6 of moving ingredient cost to a running weighted average: the
# switch-over. While off (the default), the typed cost stays in charge and the
# average is only previewed. Switched on, an ingredient's cost follows its
# running average and can no longer be typed (Ingredient#cost_locked?).
class AddIngredientCostFromAverageToCompanySettings < ActiveRecord::Migration[7.1]
  def change
    add_column :company_settings, :ingredient_cost_from_average, :boolean, default: false, null: false
    add_column :company_settings, :ingredient_cost_from_average_at, :datetime
  end
end
