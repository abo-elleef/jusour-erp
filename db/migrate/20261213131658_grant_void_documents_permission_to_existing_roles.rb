# frozen_string_literal: true

# New permission accounting:void_documents. Voiding a voucher and deleting an
# expense or income were allowed by role name (owner or accountant); they are
# now one permission any role can be given. The owner and accountant roles get
# it so nobody loses what they had. Raw SQL on
# purpose (no app models in migrations); Roles::Seeder never backfills new keys
# into roles a company already has.
class GrantVoidDocumentsPermissionToExistingRoles < ActiveRecord::Migration[7.1]
  KEY = "accounting:void_documents"

  def up
    execute <<~SQL.squish
      UPDATE roles SET permissions = permissions || '["#{KEY}"]'::jsonb, updated_at = NOW()
      WHERE key IN ('owner', 'accountant')
        AND NOT permissions @> '["#{KEY}"]'::jsonb
    SQL
  end

  def down
    execute "UPDATE roles SET permissions = permissions - '#{KEY}'"
  end
end
