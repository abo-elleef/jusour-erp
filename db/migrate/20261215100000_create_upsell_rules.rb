# frozen_string_literal: true

# POS upsell: when the cashier places or charges an order, the register suggests
# items the order usually has but this one doesn't (a drink with a meal).
# One rule is one suggestion. Rules belong to the company, not a branch.
class CreateUpsellRules < ActiveRecord::Migration[7.1]
  def change
    create_table :upsell_rules, id: :uuid do |t|
      t.references :company, type: :uuid, null: false, foreign_key: true
      # What to suggest, with its choice fixed (Cola + Medium) so accepting it
      # never opens the add popup.
      t.references :menu_item, type: :uuid, null: false, foreign_key: true
      t.references :modifier, type: :uuid, foreign_key: true
      # The order has something from these categories or these items. Both
      # empty: every order.
      t.uuid :trigger_category_ids, array: true, default: [], null: false
      t.uuid :trigger_menu_item_ids, array: true, default: [], null: false
      # …and nothing from these categories (a drink is already on it).
      t.uuid :skip_category_ids, array: true, default: [], null: false
      t.integer :position, null: false, default: 0
      t.boolean :active, null: false, default: true
      t.timestamps
    end

    # One row per suggestion shown on an order. accepted_at is set when the
    # cashier added it; price_cents is what it added to the bill.
    create_table :upsell_events, id: :uuid do |t|
      t.references :company, type: :uuid, null: false, foreign_key: true
      t.references :order, type: :uuid, null: false, foreign_key: true, index: false
      t.references :upsell_rule, type: :uuid, foreign_key: { on_delete: :nullify }
      t.references :menu_item, type: :uuid, null: false, foreign_key: true, index: false
      t.references :modifier, type: :uuid, foreign_key: true, index: false
      t.references :user, type: :uuid, foreign_key: true
      t.references :location, type: :uuid, foreign_key: true, index: false
      t.datetime :accepted_at
      t.integer :price_cents, null: false, default: 0
      t.timestamps
    end
    add_index :upsell_events, %i[order_id upsell_rule_id], unique: true
    add_index :upsell_events, %i[company_id created_at]

    # Set when the popup was shown, so it shows once per order.
    add_column :orders, :upsell_offered_at, :datetime
  end
end
