# frozen_string_literal: true

# Split option groups: instead of one choice per item, the cashier spreads the
# item's pieces across the options (12 pieces: 4 hot + 8 cold). The group is
# flagged split, each item says how many pieces it splits, and each chosen
# option records how many it got. Existing choices keep quantity 1.
class AddSplitOptionGroups < ActiveRecord::Migration[7.1]
  def change
    add_column :modifier_groups, :split, :boolean, default: false, null: false
    add_column :menu_item_modifier_groups, :split_count, :integer
    add_column :order_item_modifiers, :quantity, :integer, default: 1, null: false
    add_check_constraint :order_item_modifiers, "quantity > 0", name: "order_item_modifiers_quantity_positive"
    add_check_constraint :menu_item_modifier_groups, "split_count IS NULL OR split_count > 0",
      name: "menu_item_modifier_groups_split_count_positive"
  end
end
