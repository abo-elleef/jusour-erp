# frozen_string_literal: true

# How the register asks for the customer, per order type, per branch
# (Location::CUSTOMER_MODES): off / optional / prompt / required. Replaces the
# pickup_customer_prompt switch: on becomes "prompt", off becomes "optional".
# The old column stays for now (Location ignores it) and is dropped later.
class AddCustomerModesToLocations < ActiveRecord::Migration[7.1]
  def up
    add_column :locations, :pickup_customer_mode, :string, null: false, default: "optional"
    add_column :locations, :table_customer_mode, :string, null: false, default: "optional"
    execute "UPDATE locations SET pickup_customer_mode = 'prompt' WHERE pickup_customer_prompt"
  end

  def down
    remove_column :locations, :pickup_customer_mode
    remove_column :locations, :table_customer_mode
  end
end
