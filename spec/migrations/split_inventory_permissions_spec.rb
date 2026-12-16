# frozen_string_literal: true

require "rails_helper"
require Rails.root.join("db/migrate/20261216070400_split_inventory_permissions")

# Deploying the split must change nobody's access: each role gets exactly the
# new keys its old ones already allowed.
RSpec.describe SplitInventoryPermissions do
  let(:company) { create(:company) }
  let(:new_keys) { described_class::SPLIT.values.flatten }

  before { Current.company = company }

  def role_with(name, permissions)
    Role.create!(company: company, name: name, permissions: permissions)
  end

  def migrate!(direction = :up)
    ActiveRecord::Migration.suppress_messages { described_class.new.public_send(direction) }
  end

  it "turns each old key into the keys it covered, and leaves other roles alone" do
    viewer = role_with("Viewer", %w[inventory:view])
    mover = role_with("Mover", %w[inventory:view inventory:manage])
    setup = role_with("Setup", %w[inventory:view inventory:settings])
    cashier = role_with("Cashier-ish", %w[pos:access])

    2.times { migrate! }

    expect(viewer.reload.permission_keys).to match_array(%w[inventory:view inventory:view_costs inventory:view_prices])
    expect(mover.reload.permission_keys).to match_array(
      %w[inventory:view inventory:manage inventory:view_costs inventory:view_prices inventory:adjust_stock inventory:transfer_stock]
    )
    expect(setup.reload.permission_keys).to match_array(
      %w[inventory:view inventory:settings] + new_keys - %w[inventory:adjust_stock inventory:transfer_stock]
    )
    expect(cashier.reload.permission_keys).to eq(%w[pos:access])
  end

  it "keeps branch levels open to the manager role whatever its setup access" do
    role = Role.find_by!(company: company, key: "manager")
    Role.connection.execute("UPDATE roles SET permissions = '[\"inventory:view\"]' WHERE id = '#{role.id}'")
    migrate!
    expect(role.reload.permission_keys).to include("inventory:edit_levels")
    expect(role.permission_keys).not_to include("inventory:edit_products")
  end

  it "matches the built-in role defaults and can be undone" do
    defaults = Role.where(company: company).to_h { |role| [role.key, role.permission_keys.sort] }
    migrate!(:down)
    expect(Role.where(company: company).flat_map(&:permission_keys) & new_keys).to be_empty
    migrate!
    expect(Role.where(company: company).to_h { |role| [role.key, role.permission_keys.sort] }).to eq(defaults)
  end
end
