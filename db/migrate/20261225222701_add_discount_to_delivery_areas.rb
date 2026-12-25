# frozen_string_literal: true

# An offer on an area's delivery fee: a percentage or an amount off, for an
# optional period. The fee itself stays the standard one the driver is paid.
class AddDiscountToDeliveryAreas < ActiveRecord::Migration[7.1]
  def change
    change_table :delivery_areas, bulk: true do |t|
      t.string :discount_type
      t.decimal :discount_value, precision: 10, scale: 2
      t.datetime :discount_starts_at
      t.datetime :discount_ends_at
    end
  end
end
