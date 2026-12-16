# frozen_string_literal: true

# Adding a product gets its own permission, apart from editing one. Every role
# that could do both keeps both; owners untick "Add products" afterwards.
#
# Raw SQL on purpose (no app models in migrations).
class SplitAddProductsPermission < ActiveRecord::Migration[7.1]
  def up
    execute <<~SQL.squish
      UPDATE roles SET permissions = permissions || '["inventory:add_products"]'::jsonb, updated_at = NOW()
      WHERE permissions @> '["inventory:edit_products"]'::jsonb
        AND NOT permissions @> '["inventory:add_products"]'::jsonb
    SQL
  end

  def down
    execute "UPDATE roles SET permissions = permissions - 'inventory:add_products'"
  end
end
