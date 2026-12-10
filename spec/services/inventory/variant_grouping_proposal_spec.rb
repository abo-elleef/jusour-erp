# frozen_string_literal: true

require "rails_helper"

RSpec.describe Inventory::VariantGroupingProposal do
  let(:company) { create(:company, business_type: "distribution") }
  let(:category) { create(:ingredient_category, company: company) }

  before { Current.company = company }

  def product(name, code = nil)
    create(:ingredient, company: company, ingredient_category: category, name: name, unit: "pieces", **(code ? { code: code } : {}))
  end

  it "groups names that differ only in the last word" do
    %w[A1 A2 A3.5].each { |s| product("Parion #{s}") }
    product("parion Flow A1")
    product("Parion Flow A2")
    product("Bond Key")

    proposals = described_class.call(ingredients: Ingredient.all)

    expect(proposals.map { |p| [p.family_name, p.values] }).to eq([
      ["Parion", %w[A1 A2 A3.5]],
      ["Parion Flow", %w[A1 A2]]
    ])
    expect(proposals.map(&:source).uniq).to eq([:name])
  end

  it "groups dotted codes under the name they share" do
    product("Burs - Made in Italy", "21")
    product("Burs - Made in Italy - round blue 016", "21.1")
    product("Burs - Made in Italy - flame red 012", "21.2")

    proposal = described_class.call(ingredients: Ingredient.all).sole

    expect(proposal).to have_attributes(family_name: "Burs - Made in Italy", source: :code)
    expect(proposal.values).to eq(["round blue 016", "flame red 012"])
  end

  it "offers the name of a saved list that holds every value" do
    OptionPreset.create!(company: company, name: "Shade", values: %w[A1 A2 A3 B1])
    product("Myra A1")
    product("Myra A2")

    expect(described_class.call(ingredients: Ingredient.all).sole.option_name).to eq("Shade")
  end

  it "lists active products first and marks the inactive copy of a value as the duplicate" do
    old = product("Parion A1")
    old.update!(active: false)
    product("Parion A2")
    current = product("Parion A1 ")

    proposal = described_class.call(ingredients: Ingredient.order(:id)).sole

    expect(proposal.members.last.ingredient).to eq(old)
    expect(proposal.members.find { |m| m.ingredient == old }.duplicate).to be(true)
    expect(proposal.members.find { |m| m.ingredient == current }.duplicate).to be(false)
    expect(proposal).to be_active
  end

  it "counts a group as active only with two active products" do
    product("Myra A1")
    product("Myra A2").update!(active: false)

    expect(described_class.call(ingredients: Ingredient.all).sole).not_to be_active
  end
end
