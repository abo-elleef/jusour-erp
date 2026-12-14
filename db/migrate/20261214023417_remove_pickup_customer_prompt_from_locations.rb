# frozen_string_literal: true

# Replaced by pickup_customer_mode (20261213193945, which copied it across). The
# app has ignored it since that deploy, so it can go in one step.
class RemovePickupCustomerPromptFromLocations < ActiveRecord::Migration[7.1]
  def up
    remove_column :locations, :pickup_customer_prompt
  end

  def down
    add_column :locations, :pickup_customer_prompt, :boolean, null: false, default: false
    execute "UPDATE locations SET pickup_customer_prompt = TRUE WHERE pickup_customer_mode = 'prompt'"
  end
end
