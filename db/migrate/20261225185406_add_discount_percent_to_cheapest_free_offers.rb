# frozen_string_literal: true

# "Take 2, half off the cheapest": the cheapest piece can be marked down by a
# percentage. 100 is the free piece every offer gave until now.
class AddDiscountPercentToCheapestFreeOffers < ActiveRecord::Migration[7.1]
  def change
    add_column :cheapest_free_offers, :discount_percent, :integer, null: false, default: 100
  end
end
