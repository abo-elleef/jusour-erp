# frozen_string_literal: true

require "rails_helper"

RSpec.describe Inventory::RunningAverageSwitch do
  let(:company) { create(:company) }
  let(:user) { create(:user, company: company, wages_account_code: 2501) }
  let(:branch) { create(:location, company: company) }
  let(:mains) { create(:category, company: company, name: "Mains") }
  let(:today) { Date.current }

  def ingredient(name, typed:, average:, on_hand: 0)
    create(:ingredient, company: company, name: name, cost_per_unit_cents: typed, quantity_on_hand: on_hand)
      .tap { |ing| ing.update_columns(average_cost_cents: average) }
  end

  # Beef typed 200 / average 300; Bun typed 100 / average 100 (no change);
  # Salt never bought (no average).
  let!(:beef) { ingredient("Beef", typed: 200, average: 300, on_hand: 5) }
  let!(:bun) { ingredient("Bun", typed: 100, average: 100) }
  let!(:salt) { ingredient("Salt", typed: 50, average: nil) }
  let!(:burger) do
    create(:menu_item, company: company, name: "Burger", base_price_cents: 1000, category: mains).tap do |item|
      Recipe.create!(menu_item: item, ingredient: beef, quantity_used: 1, unit: "kg")
      Recipe.create!(menu_item: item, ingredient: bun, quantity_used: 1, unit: "kg")
    end
  end

  before do
    Current.company = company
    order = create(:order, user: user, company: company, location: branch, status: "completed",
                           subtotal_cents: 0, total_cents: 0, created_at: Time.zone.now.change(hour: 12))
    create(:order_item, order: order, menu_item: burger, quantity: 10, unit_price_cents: 1000)
  end

  describe ".preview" do
    subject(:preview) { described_class.preview(end_date: today) }

    it "lists only ingredients whose average differs from the typed cost" do
      expect(preview.ingredients.map { |r| r.ingredient.name }).to eq(%w[Beef])
      row = preview.ingredients.first
      expect(row.change_pct).to eq(50)
      expect(row.far?).to be(false)
      expect(row.in_recipes).to be(true)
      expect(row.value_change_cents).to eq(500) # 5 on hand × (300 − 200)
      expect(preview.following_count).to eq(2) # Beef and Bun; Salt has no average
    end

    it "reprices the period's sales at the averages" do
      item = preview.items.first
      expect(item.menu_item).to eq(burger)
      expect(item.cost_now_cents).to eq(3_000)   # 10 × (200 + 100)
      expect(item.cost_after_cents).to eq(4_000) # 10 × (300 + 100)
      expect(item.pct_now).to eq(30.0)
      expect(item.pct_after).to eq(40.0)
      expect([preview.pct_now, preview.pct_after]).to eq([30.0, 40.0])
    end

    it "leaves inactive ingredients out" do
      ingredient("Old cheese", typed: 100, average: 400, on_hand: 2).update_columns(active: false)

      expect(preview.ingredients.map { |r| r.ingredient.name }).to eq(%w[Beef])
      expect(preview.following_count).to eq(2)
      expect(preview.value_change_cents).to eq(500)
    end

    it "flags a typed cost of zero as far off" do
      beef.update_columns(cost_per_unit_cents: 0)

      row = preview.ingredients.first
      expect(row.change_pct).to be_nil
      expect(row.far?).to be(true)
    end
  end

  describe ".switch_on!" do
    it "copies each average into the cost, records it in the history and turns the setting on" do
      expect { described_class.switch_on! }.to change { beef.audits.count }.by(1)

      expect(beef.reload.cost_per_unit_cents.to_d).to eq(300)
      expect(salt.reload.cost_per_unit_cents.to_d).to eq(50)
      expect(company.reload.ingredient_cost_from_average?).to be(true)
      expect(CompanySetting.current.ingredient_cost_from_average_at).to be_present
      expect(beef.cost_locked?).to be(true)
      expect(salt.cost_locked?).to be(false)
    end

    it "leaves an inactive ingredient's typed cost alone" do
      old = ingredient("Old cheese", typed: 100, average: 400)
      old.update_columns(active: false)

      described_class.switch_on!

      expect(old.reload.cost_per_unit_cents.to_d).to eq(100)
    end

    it "then lets receipts move the cost, which they do not before" do
      Inventory::RunningAverageCost.record!(ingredient: beef, quantity: 5, value_cents: 2_000) # 5 at 400
      expect(beef.reload.cost_per_unit_cents.to_d).to eq(200)

      described_class.switch_on!
      Inventory::RunningAverageCost.record!(ingredient: beef, quantity: 5, value_cents: 2_500) # 5 at 500

      beef.reload
      expect(beef.cost_per_unit_cents.to_d).to eq(beef.average_cost_cents.to_d)
      expect(beef.cost_per_unit_cents.to_d).to be > 300
    end

    it "stands the nightly manufactured-cost sync down" do
      described_class.switch_on!

      expect(Inventory::SyncManufacturedCostService.call_for_company).to eq([])
    end
  end

  describe ".switch_off!" do
    it "keeps every cost and unlocks it" do
      described_class.switch_on!
      described_class.switch_off!

      expect(beef.reload.cost_per_unit_cents.to_d).to eq(300)
      expect(company.reload.ingredient_cost_from_average?).to be(false)
      expect(beef.cost_locked?).to be(false)
    end
  end
end
