# frozen_string_literal: true

# New permissions customers:delete (delete and restore) and customers:destroy
# (delete permanently). Deleting a customer was allowed by role name, owner
# only, so only owner roles get them; the owner ticks them for other roles.
# Raw SQL on purpose (no app models in migrations); Roles::Seeder never
# backfills new keys into roles a company already has.
class GrantCustomerDeletePermissionsToOwnerRoles < ActiveRecord::Migration[7.1]
  KEYS = %w[customers:delete customers:destroy].freeze

  def up
    KEYS.each do |key|
      execute <<~SQL.squish
        UPDATE roles SET permissions = permissions || '["#{key}"]'::jsonb, updated_at = NOW()
        WHERE key = 'owner' AND NOT permissions @> '["#{key}"]'::jsonb
      SQL
    end
  end

  def down
    KEYS.each { |key| execute "UPDATE roles SET permissions = permissions - '#{key}'" }
  end
end
