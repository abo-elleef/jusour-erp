# frozen_string_literal: true

require "rails_helper"

RSpec.describe Inventory::RepairConvertedAverages do
  let(:company) { Current.company }
  let(:kitchen) { create(:location, :central_kitchen) }
  let(:user) { create(:user, company: company) }
  let(:gram) { Unit.create!(name: "test gram", company: company) }
  let(:repair) { described_class.new }

  before { CompanySetting.current_or_initialize.update!(ingredient_cost_from_average: true) }

  # 10 kilos at 177.00 a kilo, then moved to the gram the way the bug left it:
  # everything converted but the running average.
  def converted(name, fixed: false)
    create(:ingredient, name: name, unit: "kg", quantity_on_hand: 0, cost_per_unit_cents: 17_700).tap do |ing|
      StockAdjustment.create!(ingredient: ing, location: kitchen, quantity_delta: 10, adjustment_type: "manual_add",
        user: user, batch_cost_per_unit_cents: 17_700, maintain_batches: true)
      ing.update_columns(average_cost_cents: 17_700, average_cost_at: 1.day.ago)
      Inventory::RebaseIngredient.call(ingredient: ing, new_unit: gram, per_old_unit: 1000)
      ing.update_columns(average_cost_cents: 17_700) unless fixed
      ing.reload
    end
  end

  def receive(ingredient, quantity, unit_cents)
    Inventory::RunningAverageCost.record!(ingredient: ingredient, quantity: quantity, value_cents: quantity * unit_cents)
    Inventory::BatchLedger.add(ingredient: ingredient, location: kitchen, quantity: quantity,
      cost_per_unit_cents: unit_cents, received_on: Date.current)
    ingredient.reload
  end

  it "divides an average nothing has moved since the change, leaving the cost alone" do
    flour = converted("Flour")
    expect(repair.rows.map { |r| [r.ingredient, r.kind, r.new_cents, r.cost_wrong?] }).to eq([[flour, :stale, 17.7, false]])

    expect { repair.apply! }.not_to change { flour.reload.audits.count }
    expect([flour.reload.average_cost_cents, flour.cost_per_unit_cents]).to eq([17.7, 17.7])
  end

  it "restarts a blended average from the stock on hand, and corrects the cost in the history" do
    sauce = receive(converted("Sauce"), 10_000, 19)
    expect(sauce.cost_per_unit_cents).to be > 8_000

    row = repair.rows.sole
    expect([row.kind, row.source, row.cost_wrong?]).to eq([:blended, "stock", true])
    repair.apply!
    expect(sauce.reload.average_cost_cents).to eq(18.35)
    expect(sauce.cost_per_unit_cents).to eq(18.35)
    expect(sauce.audits.last.audited_changes).to have_key("cost_per_unit_cents")
  end

  it "lists nothing the second time" do
    converted("Flour")
    receive(converted("Sauce"), 10_000, 19)
    repair.apply!
    expect(described_class.new.rows).to be_empty
  end

  it "ignores a correct conversion, before and after its next receipt" do
    sugar = converted("Sugar", fixed: true)
    expect(described_class.new.rows).to be_empty
    receive(sugar, 10_000, 19)
    expect(described_class.new.rows).to be_empty
  end

  it "writes nothing until applied, and skips an average that moved in between" do
    flour = converted("Flour")
    repair.rows
    expect(flour.reload.average_cost_cents).to eq(17_700)

    flour.update_columns(average_cost_cents: 500)
    expect(repair.apply!).to be_empty
    expect(flour.reload.average_cost_cents).to eq(500)
  end

  it "lists a batch made from an input whose cost was wrong" do
    sauce = receive(converted("Sauce"), 10_000, 19)
    dip = create(:ingredient, name: "Dip", unit: "pieces", quantity_on_hand: 0, cost_per_unit_cents: 0)
    template = ManufacturingTemplate.create!(name: "Make dip", output_ingredient: dip, yield_quantity: 10, active: false)
    ManufacturingTemplateLine.create!(manufacturing_template: template, ingredient: sauce, quantity_used: 100)
    template.update!(active: true)
    run = Inventory::RunManufacturingService.new(template: template.reload, user: user, location: kitchen,
      shelf_life_days: 3, runs_count: 1).call

    suspect = repair.suspect_runs.sole
    expect([suspect.run, suspect.output]).to eq([run, dip])
    expect(suspect.expected_cents).to be_within(0.5).of(183.5)
  end
end
