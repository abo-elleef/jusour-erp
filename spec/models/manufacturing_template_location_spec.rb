# frozen_string_literal: true

require "rails_helper"

RSpec.describe ManufacturingTemplateLocation do
  let(:company) { create(:company) }
  let(:category) { create(:ingredient_category, company: company) }
  let(:input) { create(:ingredient, company: company, ingredient_category: category) }
  let(:output) { create(:ingredient, company: company, ingredient_category: category) }
  let(:branch) { create(:location, company: company) }
  let(:kitchen) { create(:location, :central_kitchen, company: company) }

  before { Current.company = company }

  def template(name, **attrs)
    record = ManufacturingTemplate.new(company: company, name: name, output_ingredient: output, yield_quantity: 1, active: true, **attrs)
    record.manufacturing_template_lines.build(ingredient: input, quantity_used: 1)
    record
  end

  it "is recorded by hand where nothing was set" do
    record = template("Rice")
    record.save!
    expect(record.recorded_by_hand_at?(branch)).to be(true)
  end

  it "remembers the day a branch became automatic, and forgets it when switched back" do
    record = template("Rice")
    setting = record.manufacturing_template_locations.build(location: branch, mode: "automatic")
    record.save!
    expect(setting.automatic_since).to eq(BusinessDay.current_date(location: branch))

    setting.update!(mode: "manual")
    expect(setting.automatic_since).to be_nil
  end

  it "is automatic at branches only" do
    record = template("Rice")
    record.manufacturing_template_locations.build(location: kitchen, mode: "automatic")
    expect(record).not_to be_valid
    expect(described_class.modes_for(kitchen)).to eq(%w[manual not_made])
  end

  it "allows one automatic template per item at a branch" do
    first = template("Rice")
    first.manufacturing_template_locations.build(location: branch, mode: "automatic")
    first.save!
    second = template("Rice again")
    second.manufacturing_template_locations.build(location: branch, mode: "automatic")

    expect(second).not_to be_valid
    expect(second.errors.full_messages.to_sentence).to include("Rice", branch.name)

    second.active = false
    expect(second).to be_valid
  end
end
