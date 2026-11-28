# frozen_string_literal: true

# New permission sales:coach — start a comment thread on any lead or customer
# activity you can see. Granted to every role that both works leads and sees
# every rep's content (managers, sub-managers, the owner), the people who
# review reps today; the owner trims it per role afterwards. Raw SQL on
# purpose (no app models in migrations); Roles::Seeder never backfills new keys
# into roles a company already has.
class GrantSalesCoachToExistingRoles < ActiveRecord::Migration[7.1]
  KEY = "sales:coach"

  def up
    execute <<~SQL.squish
      UPDATE roles SET permissions = permissions || '["#{KEY}"]'::jsonb, updated_at = NOW()
      WHERE permissions @> '["leads:manage", "sales:see_all"]'::jsonb
        AND NOT permissions @> '["#{KEY}"]'::jsonb
    SQL
  end

  def down
    execute "UPDATE roles SET permissions = permissions - '#{KEY}'"
  end
end
