# frozen_string_literal: true

# A branch may have its cashiers count the drawer without seeing what it should
# hold. The figures appear once the drawer is closed.
class AddBlindDrawerCloseToLocations < ActiveRecord::Migration[7.1]
  def change
    add_column :locations, :blind_drawer_close, :boolean, default: false, null: false
  end
end
