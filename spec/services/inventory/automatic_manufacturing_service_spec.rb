# frozen_string_literal: true

require "rails_helper"

RSpec.describe Inventory::AutomaticManufacturingService do
  include ActiveSupport::Testing::TimeHelpers
  let(:company) { create(:company) }
  let!(:owner) { create(:user, :owner, company: company) }
  let(:branch) { create(:location, company: company, name: "Restaurant") }
  let(:category) { create(:ingredient_category, company: company) }
  let(:raw) { stocked("Raw rice", unit: "kg", on_hand: 100) }
  let(:cooked) { stocked("Cooked rice", unit: "kg", on_hand: 0) }
  let(:today) { Date.new(2026, 12, 15) }

  before { Current.company = company }

  around { |example| travel_to(Time.zone.local(2026, 12, 15, 14)) { example.run } }

  def stocked(name, unit:, on_hand:)
    ingredient = create(:ingredient, company: company, ingredient_category: category, name: name, unit: unit,
      cost_per_unit_cents: 100, quantity_on_hand: 0, reorder_threshold: 0)
    move(ingredient, on_hand, "manual_add") if on_hand.positive?
    ingredient
  end

  def move(ingredient, quantity, type = "consumption", location: branch, **attrs)
    StockAdjustment.create!(ingredient: ingredient, user: owner, location: location, quantity_delta: quantity,
      adjustment_type: type, maintain_batches: true, **attrs)
  end

  # 1 raw makes 2.4 cooked, as SAQR's rice does.
  def automatic_template(name: "Rice", input: raw, output: cooked, used: 1, yields: 2.4, since: today - 10, **attrs)
    template = ManufacturingTemplate.new(company: company, name: name, output_ingredient: output,
      yield_quantity: yields, yield_unit: output.unit, active: true, **attrs)
    template.manufacturing_template_lines.build(ingredient: input, quantity_used: used, unit: input.unit)
    template.manufacturing_template_locations.build(location: branch, mode: "automatic")
    template.save!
    template.manufacturing_template_locations.first.update_columns(automatic_since: since)
    template
  end

  def balance(ingredient) = Inventory::BatchLedger.balance_at(ingredient, branch)
  def cook(date = today) = described_class.new(location: branch, business_date: date).call

  it "cooks what the branch sold that day and takes the raw items for it" do
    automatic_template
    move(cooked, -24)

    run = cook.sole

    expect(run).to have_attributes(automatic: true, occurred_on: today, location: branch, user: owner)
    expect(run.runs_count).to eq(10)
    expect(balance(cooked)).to eq(0)
    expect(balance(raw)).to eq(90)
  end

  it "records nothing the second time, and only the difference after more sales" do
    automatic_template
    move(cooked, -24)
    cook

    expect(cook).to be_empty

    move(cooked, -12)
    expect(cook.sole.runs_count).to eq(5)
    expect(balance(cooked)).to eq(0)
  end

  it "uses cooked stock left over before cooking more" do
    automatic_template
    move(cooked, 10, "manual_add", created_at: 1.day.ago)
    move(cooked, -34)

    expect(cook.sole.runs_count).to eq(10)
    expect(balance(cooked)).to eq(0)
  end

  it "leaves an old negative balance for a stock count" do
    automatic_template
    move(cooked, -187, created_at: 5.days.ago)
    move(cooked, -24)

    cook
    cook

    expect(balance(cooked)).to eq(-187)
    expect(balance(raw)).to eq(90)
  end

  it "counts waste and transfers, but not a count correction" do
    automatic_template
    move(cooked, -20)
    move(cooked, -8.8, "waste_prep")
    move(cooked, 4.8, "transfer_in")
    move(cooked, -7.2, "cycle_count_correction")

    expect(cook.sole.runs_count).to eq(10)
    expect(balance(cooked)).to eq(-7.2)
  end

  it "subtracts a run already recorded by hand for the day" do
    template = automatic_template
    move(cooked, -24)
    Inventory::RunManufacturingService.new(template: template, user: owner, location: branch, runs_count: 4,
      shelf_life_days: 1, occurred_on: today, automatic: true).call

    expect(cook.sole.runs_count).to eq(6)
  end

  it "reads an after-midnight order on its own business day" do
    automatic_template
    order = create(:order, company: company, location: branch, user: owner, business_date: today - 1)
    move(cooked, -24, source: order)

    expect(cook).to be_empty
    expect(cook(today - 1).sole.occurred_on).to eq(today - 1)
  end

  it "picks up a missed night, but never a day before the switch" do
    automatic_template(since: today - 1)
    move(cooked, -2.4, created_at: 2.days.ago)
    move(cooked, -4.8, created_at: 1.day.ago)
    move(cooked, -7.2)

    runs = described_class.catch_up(location: branch, through: today)

    expect(runs.map { |run| [run.occurred_on, run.runs_count] }).to eq([[today - 1, 2], [today, 3]])
    expect(balance(cooked)).to eq(-2.4)
  end

  it "produces whole pieces exactly when the runs do not divide evenly" do
    piece = stocked("Cooked strips", unit: "pieces", on_hand: 0)
    automatic_template(name: "Strips", output: piece, yields: 7)
    move(piece, -23)

    cook

    expect(balance(piece)).to eq(0)
  end

  it "keeps batches and balance equal, even when a pinch of an input rounds to nothing" do
    spice = stocked("Spice", unit: "kg", on_hand: 1)
    piece = stocked("Cooked strips", unit: "pieces", on_hand: 0)
    template = automatic_template(name: "Strips", output: piece, yields: 7)
    template.manufacturing_template_lines.create!(ingredient: spice, quantity_used: 0.003, unit: "kg")

    move(piece, -1)
    cook
    expect([balance(piece), balance(spice)]).to eq([0, 1])

    move(piece, -10)
    cook
    [raw, spice].each { |i| expect(i.stock_batches.where(location: branch).sum(:quantity_remaining)).to eq(balance(i)) }
  end

  it "sizes a template driven by its main ingredient" do
    automatic_template(control_mode: "main_ingredient", main_ingredient: raw)
    move(cooked, -24)

    expect(cook.sole.main_input_quantity).to eq(10)
    expect(balance(cooked)).to eq(0)
  end

  it "cooks the input too when another automatic template makes it" do
    plated = stocked("Plated rice", unit: "kg", on_hand: 0)
    automatic_template
    automatic_template(name: "Plating", input: cooked, output: plated, used: 2.4, yields: 1)
    move(plated, -5)

    cook

    expect([balance(plated), balance(cooked), balance(raw)]).to eq([0, 0, 95])
  end

  it "ignores inactive templates and other branches" do
    automatic_template.update!(active: false)
    move(cooked, -24)
    expect(cook).to be_empty

    other = create(:location, company: company)
    expect(described_class.new(location: other, business_date: today).call).to be_empty
  end

  it "goes on with the other templates when one cannot run" do
    automatic_template(name: "Broken").manufacturing_template_lines.delete_all
    soup = stocked("Soup", unit: "kg", on_hand: 0)
    automatic_template(name: "Soup", output: soup)
    move(cooked, -24)
    move(soup, -24)

    expect(cook.map { |run| run.manufacturing_template.name }).to eq(["Soup"])
  end

  it "tells managers once when an input goes below zero" do
    automatic_template(used: 20)
    move(cooked, -24)

    expect { cook }.to change { Notification.where(recipient: owner).count }.by(1)
    note = Notification.where(recipient: owner).order(:created_at).last
    expect(note.params["message_key"] || note.params[:message_key]).to eq("automatic_manufacturing_short")

    move(cooked, -24)
    expect { cook }.not_to(change(Notification, :count))
  end

  it "can be undone" do
    automatic_template
    move(cooked, -24)
    Inventory::ReverseManufacturingRunService.new(run: cook.sole, user: owner).call

    expect([balance(cooked), balance(raw)]).to eq([-24, 100])
  end
end
