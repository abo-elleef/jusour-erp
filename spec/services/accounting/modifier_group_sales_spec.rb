# frozen_string_literal: true

require "rails_helper"

RSpec.describe Accounting::ModifierGroupSales do
  let(:company) { create(:company) }

  # First: new records take their company from the current one.
  before { Current.company = company }

  let(:user) { create(:user, company: company) }
  let(:item) { create(:menu_item, company: company, base_price_cents: 10_000) }
  let(:today) { Date.current }
  let(:group) { ModifierGroup.create!(company: company, name: "Size") }
  let!(:single) { group.modifiers.create!(name: "Single") }
  let!(:double) { group.modifiers.create!(name: "Double", price_adjustment_cents: 5_000) }
  let(:branch) { create(:location, company: company) }

  def sell(option, quantity: 1, pieces: 1, on: today, status: "completed", location: branch)
    order = create(:order, user: user, company: company, location: location, status: status, created_at: on.to_time.change(hour: 14))
    line = create(:order_item, order: order, menu_item: item, quantity: quantity, unit_price_cents: 10_000)
    line.order_item_modifiers.create!(modifier: option, name: option.name, price_adjustment_cents: option.price_adjustment_cents, quantity: pieces)
  end

  def sales(**options)
    described_class.new(group: group, range: today..today, compare_range: (today - 1)..(today - 1), **options)
  end

  it "counts picks, share and extra price beside the compared period" do
    sell(double, quantity: 3)
    sell(single)
    sell(double, on: today - 1)
    sell(double, status: "cancelled")

    first, second = sales.rows
    expect(first).to have_attributes(modifier: double, count: 3, share_pct: 75.0, extra_cents: 15_000,
                                     previous_count: 1, previous_extra_cents: 5_000, change: 2)
    expect(second).to have_attributes(modifier: single, count: 1, share_pct: 25.0, extra_cents: 0)
    expect(sales.total).to have_attributes(count: 4, extra_cents: 15_000, previous_count: 1)
  end

  it "counts pieces, keeps the price charged then, and follows the branch" do
    sell(double, quantity: 2, pieces: 4)
    sell(double, location: create(:location, company: company))
    double.update!(price_adjustment_cents: 9_000)

    expect(sales(location_id: branch.id).total).to have_attributes(count: 8, extra_cents: 40_000)
  end

  it "lists options never picked" do
    expect(sales.rows.map { |row| [row.modifier, row.count, row.share_pct] }).to eq([[single, 0, 0], [double, 0, 0]])
  end
end
