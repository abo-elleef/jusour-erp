# frozen_string_literal: true

require "rails_helper"

# A split group spreads an item's pieces across its options: a 12-piece meal
# sold as 4 hot + 8 cold deducts exactly 4 hot and 8 cold pieces, with each
# option's recipe written for one piece.
RSpec.describe "Split option groups" do
  let(:company) { create(:company) }
  let(:user) { create(:user, company: company, wages_account_code: 2501) }
  let(:location) { create(:location, company: company) }
  let(:hot) { create(:ingredient, company: company, unit: "pieces", cost_per_unit_cents: 1_000) }
  let(:cold) { create(:ingredient, company: company, unit: "pieces", cost_per_unit_cents: 900) }
  let(:bread) { create(:ingredient, company: company, unit: "pieces", cost_per_unit_cents: 100) }
  let(:meal) { create(:menu_item, company: company, name: "Family 12", base_price_cents: 30_000) }
  let(:spice) { ModifierGroup.create!(company: company, name: "Hot or cold", split: true) }
  let(:hot_option) { spice.modifiers.create!(company: company, name: "Hot") }
  let(:cold_option) { spice.modifiers.create!(company: company, name: "Cold") }

  before do
    Current.company = company
    Recipe.create!(menu_item: meal, ingredient: bread, quantity_used: 6, unit: "pieces")
    ModifierRecipe.create!(modifier: hot_option, ingredient: hot, quantity: 1, unit: "pieces")
    ModifierRecipe.create!(modifier: cold_option, ingredient: cold, quantity: 1, unit: "pieces")
    MenuItemModifierGroup.create!(menu_item: meal, modifier_group: spice, position: 0, split_count: 12)
    [hot, cold, bread].each do |ingredient|
      ingredient.ingredient_locations.create!(location: location, quantity_on_hand: 100, reorder_threshold: 0)
      StockBatch.create!(ingredient: ingredient, location: location, quantity_received: 100, quantity_remaining: 100,
        cost_per_unit_cents: ingredient.cost_per_unit_cents, received_on: Date.current)
    end
  end

  def sell(units: 1, hot_pieces: 4, cold_pieces: 8, status: "draft")
    order = create(:order, user: user, company: company, location: location, status: status,
      subtotal_cents: 30_000 * units, total_cents: 30_000 * units, created_at: Time.zone.now.change(hour: 12))
    line = create(:order_item, order: order, menu_item: meal, quantity: units, unit_price_cents: 30_000)
    line.order_item_modifiers.create!(modifier: hot_option, name: "Hot", quantity: hot_pieces) if hot_pieces.positive?
    line.order_item_modifiers.create!(modifier: cold_option, name: "Cold", quantity: cold_pieces) if cold_pieces.positive?
    order
  end

  describe "setup rules" do
    it "is never multi-select" do
      group = ModifierGroup.create!(company: company, name: "Split", split: true, multi_select: true, max_selections: 3)
      expect([group.multi_select, group.max_selections]).to eq([false, nil])
    end

    it "needs a piece count where the group is attached, and only there" do
      link = MenuItemModifierGroup.new(menu_item: create(:menu_item, company: company), modifier_group: spice)
      expect(link).not_to be_valid
      expect(link.errors[:split_count]).to be_present

      plain = ModifierGroup.create!(company: company, name: "Size")
      other = MenuItemModifierGroup.create!(menu_item: meal, modifier_group: plain, split_count: 5)
      expect(other.split_count).to be_nil
    end

    it "cannot be ticked as changing the recipe" do
      link = meal.menu_item_modifier_groups.find_by!(modifier_group: spice)
      expect(link.update(recipe_matrix: true)).to be(false)
      expect(link.errors[:recipe_matrix]).to be_present
    end

    it "keeps a chosen option's quantity a positive whole number" do
      choice = OrderItemModifier.new(order_item: sell.order_items.first, modifier: hot_option, name: "Hot", quantity: 0)
      expect(choice).not_to be_valid
    end
  end

  it "deducts each option once per piece it got" do
    Inventory::DeductStockService.new(sell(units: 2)).call

    expect(location.ingredient_stock(hot).quantity_on_hand.to_d).to eq(100 - 8)   # 4 hot × 2 meals
    expect(location.ingredient_stock(cold).quantity_on_hand.to_d).to eq(100 - 16)  # 8 cold × 2 meals
    expect(location.ingredient_stock(bread).quantity_on_hand.to_d).to eq(100 - 12) # 6 bread × 2 meals
  end

  it "counts the same pieces in the cost figures as the deduction" do
    sell(status: "completed")
    sell(status: "completed", hot_pieces: 12, cold_pieces: 0)
    # Meal 1: 4 hot + 8 cold; meal 2: 12 hot. Bread 6 each.
    expected = (4 * 1_000 + 8 * 900 + 600) + (12 * 1_000 + 600)
    expect(Inventory::ConsumptionByCombo.new(OrderItem.all).cost_cents_by_menu_item).to eq(meal.id => expected)
  end

  it "labels a split choice once with its count in ingredient usage" do
    sell(status: "completed").update_columns(placed_at: Time.zone.now.change(hour: 12), business_date: Date.current)
    result = Inventory::IngredientUsageService.new(hot, Date.current, Date.current).call
    names = result[:sources].flat_map { |s| s[:choices].map { |c| c[:names] } }
    expect(names).to include(["Hot ×4"])
  end

  it "charges a priced split option once per piece" do
    hot_option.update!(price_adjustment_cents: 500)
    order = sell
    order.order_items.first.order_item_modifiers.find_by!(modifier: hot_option).update!(price_adjustment_cents: 500)
    expect(order.order_items.first.reload.modifier_total_cents).to eq(4 * 500)
  end
end
