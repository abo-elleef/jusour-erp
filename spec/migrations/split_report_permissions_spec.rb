# frozen_string_literal: true

require "rails_helper"
require Rails.root.join("db/migrate/20261216203801_split_report_permissions")

# Each role gets the Reports page sections it could already open, and the two
# retired keys go away.
RSpec.describe SplitReportPermissions do
  let(:restaurant) { create(:company, business_type: "restaurant") }
  let(:distributor) { create(:company, business_type: "distribution") }

  # Written straight to the column: the retired keys no longer pass Role's
  # own permission filter.
  def role_with(company, name, permissions)
    Current.company = company
    role = Role.find_or_create_by!(company: company, name: name)
    role.update_column(:permissions, permissions)
    role
  end

  def migrate!(direction = :up)
    ActiveRecord::Migration.suppress_messages { described_class.new.public_send(direction) }
  end

  def keys(role) = role.reload.permission_keys.grep(/\Areports:/).sort

  it "turns the old report keys into the sections they opened" do
    accounts = role_with(restaurant, "Accounts", %w[accounting:reports])
    ledgers = role_with(restaurant, "Ledgers", %w[accounting:ledgers])
    store = role_with(restaurant, "Store", %w[inventory:view])
    buyer = role_with(restaurant, "Buyer", %w[inventory:view inventory:view_costs])
    payroll = role_with(restaurant, "Payroll", %w[payroll:view])
    cashier = role_with(restaurant, "Cashier-ish", %w[pos:access])

    migrate!

    expect(keys(accounts)).to eq(%w[reports:cash reports:daily reports:menu reports:purchases reports:sales reports:statements])
    expect(keys(ledgers)).to eq(%w[reports:cash])
    expect(keys(store)).to eq(%w[reports:inventory])
    expect(keys(buyer)).to eq(%w[reports:inventory reports:purchases])
    expect(keys(payroll)).to eq(%w[reports:staff])
    expect(keys(cashier)).to be_empty
    expect(accounts.reload.permission_keys).not_to include("accounting:reports")
  end

  it "gives the sales section to customer managers only where the company sells on credit, and never to a rep" do
    floor = role_with(restaurant, "Floor", %w[customers:manage sales:see_all])
    seller = role_with(distributor, "Seller", %w[customers:manage sales:see_all])
    rep = role_with(distributor, "Rep", %w[customers:manage leads:reports])
    lead_boss = role_with(distributor, "Lead boss", %w[leads:reports sales:see_all])
    owner = role_with(distributor, "Owner", %w[customers:manage]) # the built-in role, key "owner"

    migrate!

    expect(keys(floor)).to be_empty
    expect(keys(seller)).to eq(%w[reports:sales])
    expect(keys(rep)).to be_empty
    expect(keys(lead_boss)).to eq(%w[reports:sales])
    expect(owner.key).to eq("owner")
    expect(keys(owner)).to eq(%w[reports:sales])
    expect(rep.reload.permission_keys).not_to include("leads:reports")
  end

  it "is idempotent" do
    role = role_with(restaurant, "Accounts", %w[accounting:reports])
    migrate!
    first = role.reload.permission_keys.sort
    migrate!
    expect(role.reload.permission_keys.sort).to eq(first)
  end
end
