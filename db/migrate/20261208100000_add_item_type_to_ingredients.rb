# frozen_string_literal: true

# A vendor can bill things that are not goods: delivery, transport, a tax line,
# packaging design. They are still picked on invoice lines like any item, but a
# "service" item never holds stock and posts to its own expense account instead
# of Purchases 5100.
class AddItemTypeToIngredients < ActiveRecord::Migration[7.1]
  def change
    add_column :ingredients, :item_type, :string, default: "stock", null: false
    add_reference :ingredients, :expense_category, type: :uuid, foreign_key: true, null: true
    add_index :ingredients, %i[company_id item_type]
  end
end
