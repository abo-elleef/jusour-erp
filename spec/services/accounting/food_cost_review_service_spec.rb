# frozen_string_literal: true

require "rails_helper"

RSpec.describe Accounting::FoodCostReviewService do
  let(:company) { create(:company) }
  let(:user) { create(:user, company: company, wages_account_code: 2501) }
  let(:branch) { create(:location, company: company, name: "Maadi", food_cost_target_pct: 25) }
  let(:other_branch) { create(:location, company: company, name: "Zamalek", food_cost_target_pct: 40) }
  let(:mains) { create(:category, company: company, name: "Mains") }
  let(:today) { Date.current }

  # Each item's recipe: `parts` is { ingredient name => cost }, one unit of each.
  def item(name, price:, parts:)
    menu_item = create(:menu_item, company: company, name: name, base_price_cents: price, category: mains)
    parts.each do |ingredient_name, cost|
      ingredient = create(:ingredient, company: company, name: ingredient_name, cost_per_unit_cents: cost)
      Recipe.create!(menu_item: menu_item, ingredient: ingredient, quantity_used: 1, unit: "kg")
    end
    menu_item
  end

  def order(location: branch, status: "completed")
    create(:order, user: user, company: company, location: location, status: status,
                   subtotal_cents: 0, total_cents: 0, created_at: Time.zone.now.change(hour: 12))
  end

  def sell(order, menu_item, units)
    create(:order_item, order: order, menu_item: menu_item, quantity: units, unit_price_cents: menu_item.base_price_cents)
  end

  # Menu engineering over these: popular ≥ 17.5% of 24 units, average margin 467.
  let!(:burger) { item("Burger", price: 1000, parts: { "Beef" => 200, "Bun" => 100 }) } # 30%, star
  let!(:fries)  { item("Fries",  price: 400,  parts: { "Potato" => 300 }) }             # 75%, plowhorse
  let!(:steak)  { item("Steak",  price: 2000, parts: { "Sirloin" => 500 }) }            # 25%, puzzle
  let!(:salad)  { item("Salad",  price: 500,  parts: { "Greens" => 400 }) }             # 80%, dog
  let!(:water)  { item("Water",  price: 600,  parts: {}) }                              # no recipe

  before do
    Current.company = company
    o = order
    sell(o, burger, 10)
    sell(o, fries, 10)
    sell(o, steak, 2)
    sell(o, salad, 2)
    sell(o, water, 20)
    sell(order(status: "cancelled"), salad, 50) # never counted
  end

  def rows(result = described_class.new(today, today).call) = result.rows.index_by { |r| r.menu_item.name }

  it "measures each item against its branch's target and ranks the review by money above target" do
    result = described_class.new(today, today).call
    burger_row = rows(result)["Burger"]

    expect(burger_row.food_cost_pct).to eq(30.0)
    expect(burger_row.target_pct).to eq(25.0)
    expect(burger_row.gap_pts).to eq(5.0)
    expect(burger_row.over_cents).to eq(500) # 3,000 cost − 25% of 10,000
    expect(rows(result)["Steak"].status).to eq("within")
    expect(rows(result)["Water"].status).to eq("no_recipe")
    expect(result.counts).to eq("over" => 3, "no_recipe" => 1, "within" => 1)

    # Fries 3,000 − 1,000 = 2,000; Salad 800 − 250 = 550; Burger 500; then no recipe.
    expect(result.review_rows.map { |r| r.menu_item.name }).to eq(%w[Fries Salad Burger Water])
  end

  it "weights the target by where the item sold" do
    sell(order(location: other_branch), burger, 10)
    burger_row = rows["Burger"]

    # 10,000 at 25% + 10,000 at 40% = 6,500 target on 20,000 sales.
    expect(burger_row.target_pct).to eq(32.5)
    expect(burger_row.over?).to be(false)
  end

  it "narrows to one branch, with that branch's target" do
    sell(order(location: other_branch), burger, 10)
    burger_row = rows(described_class.new(today, today, location_id: other_branch.id).call)["Burger"]

    expect(burger_row.units).to eq(10)
    expect(burger_row.target_pct).to eq(40.0)
  end

  it "keeps no-recipe sales out of the overall food cost and reports them apart" do
    totals = described_class.new(today, today).call.totals

    # Costed: 10,000 + 4,000 + 4,000 + 1,000 sales, 3,000 + 3,000 + 1,000 + 800 cost.
    expect(totals[:food_cost_pct]).to eq(41.1)
    expect(totals[:uncosted_sales_cents]).to eq(12_000)
    expect(totals[:over_cents]).to eq(3_050)
  end

  it "recommends by menu engineering class and the main ingredient" do
    r = rows
    expect(r["Burger"].recommendations.map(&:kind)).to eq(%w[portion reprice]) # beef is 67% of its cost
    expect(r["Burger"].recommendations.last.details).to include(price_cents: 1200, current_cents: 1000)
    expect(r["Fries"].recommendations.map(&:kind)).to eq(%w[portion reprice])
    expect(r["Salad"].recommendations.map(&:kind)).to eq(%w[portion rework])
    expect(r["Steak"].recommendations).to be_empty
    expect(r["Water"].recommendations.map(&:kind)).to eq(%w[no_recipe])
  end

  it "blames the promo when the item is within target at list price" do
    o = order
    line = sell(o, steak, 4) # 8,000 at list; 2,000 cost = 25%
    promo = create(:menu_promo, company: company, menu_item: steak, promo_price_cents: 1000)
    o.order_discounts.create!(menu_promo: promo, order_item: line, description: "Promo", amount_cents: 4000)
    steak_row = rows["Steak"]

    # 6 sold: 12,000 list, 8,000 after promo; 3,000 cost.
    expect(steak_row.list_food_cost_pct).to eq(25.0)
    expect(steak_row.food_cost_pct).to eq(37.5)
    expect(steak_row.recommendations.map(&:kind)).to include("promo")
  end

  it "agrees with the dashboard and usage report figure, promos included" do
    o = order
    line = sell(o, steak, 4)
    promo = create(:menu_promo, company: company, menu_item: steak, promo_price_cents: 1000)
    o.order_discounts.create!(menu_promo: promo, order_item: line, description: "Promo", amount_cents: 4000)
    page = described_class.new(today, today).call.totals
    dashboard = Accounting::FoodCostService.new(today, today).call

    expect(dashboard[:overall_food_cost_pct]).to eq(page[:food_cost_pct])
    expect(dashboard[:total_revenue_cents]).to eq(page[:sales_cents])
    expect(dashboard[:total_cost_cents]).to eq(page[:cost_cents])
    expect(dashboard[:items].find { |i| i[:item] == steak }[:revenue_cents]).to eq(8_000) # 12,000 list − 4,000 promo
  end

  it "flags a missing ingredient cost even on an item within target" do
    free = create(:ingredient, company: company, name: "Salt", cost_per_unit_cents: 0)
    Recipe.create!(menu_item: steak, ingredient: free, quantity_used: 1, unit: "kg")
    steak_row = rows["Steak"]

    expect(steak_row.status).to eq("within")
    expect(steak_row.recommendations.map(&:kind)).to eq(%w[missing_cost])
    expect(described_class.new(today, today).call.review_rows.map { |r| r.menu_item.name }).to include("Steak")
  end

  it "lists a standard cost far from the last invoice once, with the items it touches" do
    potato = Ingredient.find_by!(name: "Potato")
    beef = Ingredient.find_by!(name: "Beef")
    invoice = Inventory::IngredientLastInvoiceCost::Result
    allow(Inventory::IngredientLastInvoiceCost).to receive(:batch_call).and_wrap_original do |_original, ingredients|
      ingredients.index_with do |ing|
        { potato.id => invoice.new(unit_cost_cents: 360, invoice: nil, invoice_count: 1), # +20%
          beef.id => invoice.new(unit_cost_cents: 210, invoice: nil, invoice_count: 1) }[ing.id] # +5%: fine
      end
    end
    result = described_class.new(today, today).call

    expect(result.cost_checks.map { |c| [c.cost.ingredient.name, c.cost.diff_pct, c.menu_items.map(&:name)] })
      .to eq([["Potato", 20, ["Fries"]]])
    expect(result.cost_checks.first.period_cost_cents).to eq(3_000)
    expect(rows(result)["Fries"].recommendations.map(&:kind).first).to eq("stale_cost")
  end
end
