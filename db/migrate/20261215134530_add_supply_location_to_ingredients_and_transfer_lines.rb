# frozen_string_literal: true

# Some items may only be sent to branches from one central kitchen, whichever
# kitchen the branch addressed its request to. `ingredients.supply_location_id`
# is that rule; `stock_transfer_lines.source_location_id` is the kitchen a
# request line was resolved to when it was submitted. NULL on a line means it
# leaves from the transfer's own source, which is every line before this.
class AddSupplyLocationToIngredientsAndTransferLines < ActiveRecord::Migration[7.1]
  def change
    add_reference :ingredients, :supply_location, type: :uuid, null: true,
      foreign_key: { to_table: :locations, on_delete: :nullify }
    add_reference :stock_transfer_lines, :source_location, type: :uuid, null: true,
      foreign_key: { to_table: :locations }
  end
end
