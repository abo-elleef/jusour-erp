# frozen_string_literal: true

# New permission sales:manage_bundles. Owners and the roles that already see the
# whole sales area (managers) get it; reps don't, since a bundle sets a price.
# Raw SQL on purpose (no app models in migrations); Roles::Seeder never
# backfills new keys into roles a company already has.
class GrantBundlePermissionToExistingRoles < ActiveRecord::Migration[7.1]
  KEY = "sales:manage_bundles"

  def up
    execute <<~SQL.squish
      UPDATE roles SET permissions = permissions || '["#{KEY}"]'::jsonb, updated_at = NOW()
      WHERE (key = 'owner' OR permissions ? 'sales:see_all')
        AND NOT permissions @> '["#{KEY}"]'::jsonb
    SQL
  end

  def down
    execute "UPDATE roles SET permissions = permissions - '#{KEY}'"
  end
end
