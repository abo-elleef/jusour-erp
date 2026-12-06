# frozen_string_literal: true

# Storefront checkout settings: the switch, the user who owns every web order,
# the branches a visitor may pick, and the courier that serves each delivery area.
class AddStorefrontOrderingSettings < ActiveRecord::Migration[7.1]
  def change
    add_column :storefronts, :orders_enabled, :boolean, null: false, default: false
    add_reference :storefronts, :web_rep_user, type: :uuid, foreign_key: { to_table: :users }

    add_column :locations, :storefront_orders_enabled, :boolean, null: false, default: false

    add_reference :delivery_areas, :shipping_company, type: :uuid, foreign_key: true
  end
end
