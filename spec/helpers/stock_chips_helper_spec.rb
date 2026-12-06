# frozen_string_literal: true

require "rails_helper"

# Stock figures as HTML: the number stands alone and the unit sits in a chip,
# so a unit name that carries its own count ("بالته ١٢") isn't read as part of
# the quantity. The text helpers must keep returning exactly what they did.
RSpec.describe ApplicationHelper, type: :helper do
  let(:company) { Current.company }
  let(:category) { IngredientCategory.create!(name: "Cheese", position: 1, company: company) }
  let(:cheese) do
    Ingredient.create!(name: "American Cheese", ingredient_category: category, unit: "pieces",
      reorder_threshold: 0, cost_per_unit_cents: 0, quantity_on_hand: 0, company: company)
  end
  let(:pallet) { Unit.create!(name: "بالته ١٢", company: company) }
  let(:pieces) { helper.ingredient_unit_label("pieces") }

  before { cheese.ingredient_units.create!(unit: pallet, base_units_per_unit: 12, company: company) }

  def chips(html)
    Nokogiri::HTML.fragment(html).css("span.rounded-full").map(&:text)
  end

  def numbers(html)
    Nokogiri::HTML.fragment(html).css("span.tabular-nums").map(&:text)
  end

  it "puts each unit in its own chip, apart from the number" do
    html = helper.stock_chips(cheese.reload, 1519)

    expect(numbers(html)).to eq(%w[126 7])
    expect(chips(html)).to eq(["بالته ١٢", pieces])
  end

  it "reads the same as the text version" do
    cheese.reload
    plain = helper.format_stock(cheese, 1519)
    html_text = Nokogiri::HTML.fragment(helper.stock_chips(cheese, 1519)).text

    expect(plain).to eq("126 بالته ١٢ + 7 #{pieces}")
    expect(html_text.delete(" ")).to eq(plain.delete(" "))
  end

  it "signs increases and keeps decreases negative" do
    cheese.reload
    expect(numbers(helper.stock_chips_in_count_unit(cheese, 5, signed: true))).to eq(["+5"])
    expect(numbers(helper.stock_chips_in_count_unit(cheese, -5, signed: true))).to eq(["-5"])
  end

  it "escapes unit names" do
    evil = Unit.create!(name: "<b>x</b>", company: company)
    iu = cheese.ingredient_units.create!(unit: evil, base_units_per_unit: 2, company: company)

    expect(helper.stock_chips_in_pack(cheese.reload, 4, iu)).not_to include("<b>")
  end

  it "shows one figure in one unit" do
    expect(chips(helper.stock_chip(3.5, "pieces"))).to eq([pieces])
    expect(numbers(helper.stock_chip(3.5, "pieces"))).to eq(["3.5"])
  end

  it "breaks a count-unit figure down through the next smaller unit" do
    carton = Unit.create!(name: "كرتونة", company: company)
    cheese.ingredient_units.create!(unit: carton, base_units_per_unit: 372, company: company)
    cheese.reload.update!(count_unit: "كرتونة")

    html = helper.stock_chips_in_count_unit(cheese, -2830, signed: true)

    expect(numbers(html)).to eq(["-(", "7", "18", "10", ")"])
    expect(chips(html)).to eq(["كرتونة", "بالته ١٢", pieces])
  end

  it "brackets a negative figure in several units so the minus covers all of it" do
    cheese.reload
    html = helper.stock_chips(cheese, -1519)

    expect(Nokogiri::HTML.fragment(html).text.delete(" ")).to eq("-(126بالته١٢+7#{pieces})".delete(" "))
    expect(helper.format_stock(cheese, -1519)).to eq("-(126 بالته ١٢ + 7 #{pieces})")
  end

  it "keeps a single negative part as a plain minus" do
    cheese.reload
    expect(numbers(helper.stock_chips(cheese, -24))).to eq(["-2"])
  end
end
