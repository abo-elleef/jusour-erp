# frozen_string_literal: true

# inventory:view, inventory:manage and inventory:settings are split into small
# permissions (see InventoryPolicy). Every role gets the new keys that cover
# what its old ones allowed, so nobody gains or loses access; owners untick
# what they want afterwards.
#
# Branch min/max levels were open to the owner and manager roles by name, so
# those two get inventory:edit_levels even without inventory:settings.
#
# Raw SQL on purpose (no app models in migrations); Roles::Seeder never
# backfills new keys into roles a company already has.
class SplitInventoryPermissions < ActiveRecord::Migration[7.1]
  SPLIT = {
    "inventory:view" => %w[inventory:view_costs inventory:view_prices],
    "inventory:manage" => %w[inventory:adjust_stock inventory:transfer_stock],
    "inventory:settings" => %w[
      inventory:edit_products inventory:delete_products inventory:edit_units
      inventory:edit_levels inventory:edit_costs inventory:edit_prices
    ]
  }.freeze

  def up
    SPLIT.each do |old_key, new_keys|
      new_keys.each { |key| grant(key, "permissions @> '[\"#{old_key}\"]'::jsonb") }
    end
    grant("inventory:edit_levels", "key IN ('owner', 'manager')")
  end

  def down
    SPLIT.values.flatten.each { |key| execute "UPDATE roles SET permissions = permissions - '#{key}'" }
  end

  private

  def grant(key, condition)
    execute <<~SQL.squish
      UPDATE roles SET permissions = permissions || '["#{key}"]'::jsonb, updated_at = NOW()
      WHERE #{condition} AND NOT permissions @> '["#{key}"]'::jsonb
    SQL
  end
end
