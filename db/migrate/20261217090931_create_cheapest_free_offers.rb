# frozen_string_literal: true

# "Take 3 sandwiches, the cheapest is free": an offer over categories rather than
# one item, worked out from everything on the order.
class CreateCheapestFreeOffers < ActiveRecord::Migration[7.1]
  def change
    create_table :cheapest_free_offers, id: :uuid do |t|
      t.references :company, type: :uuid, null: false, foreign_key: true
      # Blank: every branch.
      t.references :location, type: :uuid, foreign_key: true
      t.string :name, null: false
      # Pieces in one set, the free one included (3 = pay for 2).
      t.integer :set_size, null: false, default: 3
      t.uuid :category_ids, array: true, default: [], null: false
      # Items in those categories that don't count (a fries + cola add-on kept
      # among the sandwiches).
      t.uuid :excluded_menu_item_ids, array: true, default: [], null: false
      t.datetime :starts_at, null: false
      t.datetime :ends_at, null: false
      t.boolean :active, null: false, default: true
      t.timestamps
    end
    add_index :cheapest_free_offers, %i[company_id starts_at ends_at]

    add_reference :order_discounts, :cheapest_free_offer, type: :uuid, foreign_key: true
  end
end
