# frozen_string_literal: true

# Upsell rules trigger and skip on menu items only (the admin can still pick a
# whole category in one click; it stores that category's items). Existing
# category picks become the items in those categories. Raw SQL on purpose: no
# app models in migrations.
class UpsellRulesItemsOnly < ActiveRecord::Migration[7.1]
  def up
    add_column :upsell_rules, :skip_menu_item_ids, :uuid, array: true, default: [], null: false

    execute <<~SQL
      UPDATE upsell_rules r SET
        trigger_menu_item_ids = ARRAY(
          SELECT DISTINCT x FROM unnest(
            r.trigger_menu_item_ids ||
            ARRAY(SELECT m.id FROM menu_items m WHERE m.category_id = ANY(r.trigger_category_ids))
          ) AS x
        ),
        skip_menu_item_ids = ARRAY(
          SELECT m.id FROM menu_items m WHERE m.category_id = ANY(r.skip_category_ids)
        )
    SQL

    remove_column :upsell_rules, :trigger_category_ids
    remove_column :upsell_rules, :skip_category_ids
  end

  def down
    add_column :upsell_rules, :trigger_category_ids, :uuid, array: true, default: [], null: false
    add_column :upsell_rules, :skip_category_ids, :uuid, array: true, default: [], null: false
    remove_column :upsell_rules, :skip_menu_item_ids
  end
end
