# frozen_string_literal: true

# The choice that makes an item's "standard" version (Single, Not spicy), which
# the Recipe tab compares every other version with. Blank: the first choice.
class AddStandardModifierToMenuItemModifierGroups < ActiveRecord::Migration[7.1]
  def change
    add_reference :menu_item_modifier_groups, :standard_modifier, type: :uuid, null: true,
      foreign_key: { to_table: :modifiers, on_delete: :nullify }
  end
end
