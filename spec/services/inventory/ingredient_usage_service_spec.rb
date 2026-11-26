# frozen_string_literal: true

require "rails_helper"

RSpec.describe Inventory::IngredientUsageService do
  let(:company) { create(:company) }
  let(:user) { create(:user, company: company, wages_account_code: 2501) }
  let(:mall) { create(:location, company: company, name: "Mall") }
  let(:downtown) { create(:location, company: company, name: "Downtown") }
  let(:patty) { create(:ingredient, company: company, cost_per_unit_cents: 400) }
  let(:onion) { create(:ingredient, company: company, cost_per_unit_cents: 100) }
  let(:burger) { create(:menu_item, company: company, name: "Burger", base_price_cents: 1000) }
  let(:fries) { create(:menu_item, company: company, name: "Fries", base_price_cents: 300) }
  let(:size) { ModifierGroup.create!(company: company, name: "Size") }
  let(:extras) { ModifierGroup.create!(company: company, name: "Extras") }
  let(:double) { size.modifiers.create!(company: company, name: "Double", price_adjustment_cents: 500) }
  let(:no_onion) { extras.modifiers.create!(company: company, name: "No onion") }
  # Saturday 21 Nov 2026.
  let(:day) { Date.new(2026, 11, 21) }

  def order_at(time, location: mall)
    create(:order, user: user, company: company, status: "completed", location: location,
      subtotal_cents: 1000, total_cents: 1000, created_at: time, placed_at: time)
  end

  def line(order, item, quantity, *mods)
    order_item = create(:order_item, order: order, menu_item: item, quantity: quantity, unit_price_cents: 1000)
    mods.each { |m| order_item.order_item_modifiers.create!(modifier: m, name: m.name, price_adjustment_cents: 0) }
    order_item
  end

  before do
    Current.company = company
    Recipe.create!(menu_item: burger, ingredient: patty, quantity_used: 1, unit: "kg")
    Recipe.create!(menu_item: burger, ingredient: onion, quantity_used: 1, unit: "kg")
    ModifierRecipe.create!(company: company, modifier: double, ingredient: patty, quantity: 1)
    ModifierRecipe.create!(company: company, modifier: no_onion, ingredient: onion, quantity: -1)

    # 13:10 at Mall: 1 plain burger + 2 doubles (one also with no onion) + fries.
    lunch = order_at(Time.zone.local(2026, 11, 21, 13, 10))
    line(lunch, burger, 1)
    line(lunch, burger, 1, double)
    line(lunch, burger, 1, double, no_onion)
    line(lunch, fries, 3)
    # 01:20 that night at Downtown, still Saturday's business day: 2 plain burgers.
    line(order_at(Time.zone.local(2026, 11, 22, 1, 20), location: downtown), burger, 2)
  end

  def usage(ingredient = patty, **opts) = described_class.new(ingredient, day, day, **opts).call

  it "totals what sales used, matching the Sales & consumption figure" do
    result = usage
    expect(result[:total_quantity]).to eq(7) # 5 burgers + 2 from the Doubles
    expect(result[:total_cost_cents]).to eq(2800)
    expect(result[:units_sold]).to eq(5)
    theoretical = Inventory::IngredientConsumptionService.new(day, day).call[:rows].find { |r| r[:ingredient] == patty }[:theoretical]
    expect(result[:total_quantity]).to eq(theoretical)
  end

  it "splits each item only by the choices that change this ingredient" do
    burger_row = usage[:sources].sole
    expect(burger_row[:menu_item]).to eq(burger)
    expect(burger_row[:share_percent]).to eq(100)
    # "No onion" doesn't touch the patty, so both Doubles are one row.
    expect(burger_row[:choices].map { |c| [c[:names], c[:units], c[:per_unit], c[:quantity]] })
      .to contain_exactly([["Double"], 2, 2, 4], [[], 3, 1, 3])

    # A burger with "No onion" used none, so it is not among the onion's uses.
    onion_row = usage(onion)[:sources].sole
    expect(onion_row[:choices].map { |c| [c[:names], c[:units], c[:quantity]] }).to eq([[[], 4, 4]])
  end

  it "places use by business day and placed hour" do
    result = usage
    expect(result[:by_day]).to eq(day => 7)
    expect(result[:by_weekday_hour]).to eq([6, 13] => 5, [6, 1] => 2)
  end

  it "narrows to one branch" do
    expect(usage(location_id: downtown.id)[:total_quantity]).to eq(2)
  end

  it "keeps only the hour window, and leaves actual out" do
    result = usage(hours: [0, 1, 2])
    expect(result[:total_quantity]).to eq(2)
    expect(result[:actual_quantity]).to be_nil
    expect(usage[:actual_quantity]).to eq(0)
  end
end
