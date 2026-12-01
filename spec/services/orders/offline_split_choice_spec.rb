# frozen_string_literal: true

require "rails_helper"

# The offline register and split groups: the menu snapshot says how many pieces
# each meal splits, an online cart handed over keeps its counts, and a synced
# order saves them — or, from an older cached register that sends a single
# pick, gives that pick every piece so stock never comes off short.
RSpec.describe "Offline register split choices" do
  let(:company) { create(:company) }
  let(:branch) { create(:location, company: company) }
  let(:cashier) { create(:user, company: company, role: "cashier") }
  let(:category) { create(:category, company: company) }
  let(:meal) { create(:menu_item, company: company, category: category, name: "Family 12", base_price_cents: 30_000) }
  let(:spice) { ModifierGroup.create!(company: company, name: "Hot or cold", split: true) }
  let(:hot) { spice.modifiers.create!(company: company, name: "Hot", position: 0) }
  let(:cold) { spice.modifiers.create!(company: company, name: "Cold", position: 1) }

  before do
    Current.company = company
    TaxRate.create!(company: company, name: "VAT", rate: 0.14, tax_category: "food", active: true)
    create(:location_menu_item, location: branch, menu_item: meal, available: true)
    [hot, cold]
    meal.menu_item_modifier_groups.create!(modifier_group: spice, position: 0, split_count: 12)
  end

  it "tells the offline register each meal's piece count" do
    snapshot = Orders::OfflineSnapshotService.call(location: branch, user: cashier, workstation: nil, csrf_token: "t")
    item = snapshot[:menu][:items].find { |row| row[:id] == meal.id }

    expect(item[:modifier_groups].sole).to include(id: spice.id, split_count: 12)
  end

  it "hands an online cart over with its counts" do
    order = create(:order, user: cashier, company: company, location: branch, status: "draft")
    line = create(:order_item, order: order, menu_item: meal, quantity: 1, unit_price_cents: 30_000)
    line.order_item_modifiers.create!(modifier: hot, name: "Hot", quantity: 4)
    line.order_item_modifiers.create!(modifier: cold, name: "Cold", quantity: 8)

    handed = ApplicationController.helpers.offline_handoff_order(order)
    expect(handed[:items].sole[:modifier_quantities]).to eq(hot.id => 4, cold.id => 8)
  end

  def sync(modifiers)
    payload = {
      client_uuid: SecureRandom.uuid, offline_number: "OFF-1", created_at: 5.minutes.ago.iso8601,
      user_id: cashier.id, location_id: branch.id, order_type: "pickup", tendered_cents: 40_000,
      items: [{ menu_item_id: meal.id, quantity: 1, unit_price_cents: 30_000, modifiers: modifiers }]
    }
    Orders::SyncOfflineOrderService.call(user: cashier, payload: payload).order.order_items.sole
  end

  it "saves the counts the register sent" do
    line = sync([{ id: hot.id, name: "Hot", price_adjustment_cents: 0, quantity: 4 },
                 { id: cold.id, name: "Cold", price_adjustment_cents: 0, quantity: 8 }])
    expect(line.order_item_modifiers.to_h { |m| [m.name, m.quantity] }).to eq("Hot" => 4, "Cold" => 8)
  end

  it "gives a lone pick with no count every piece (an older cached register)" do
    line = sync([{ id: cold.id, name: "Cold", price_adjustment_cents: 0 }])
    expect(line.order_item_modifiers.sole.quantity).to eq(12)
  end
end
