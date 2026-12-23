# frozen_string_literal: true

require "rails_helper"

# A sign has no direction of its own, so on an Arabic page it must be tied to
# the left of its number.
RSpec.describe ApplicationHelper, type: :helper do
  def ar(&) = I18n.with_locale(:ar, &)
  def en(&) = I18n.with_locale(:en, &)

  it "ties the minus to the left of the number on Arabic pages only" do
    expect(ar { helper.format_amount(-500) }).to eq("\u2066-5.00\u2069")
    expect(ar { helper.format_amount(500) }).to eq("5.00")
    expect(en { helper.format_amount(-500) }).to eq("-5.00")
  end

  it "puts the minus before the currency symbol" do
    expect(en { helper.format_money(-500) }).to eq("-#{helper.plain_money(500)}")
    expect(ar { helper.format_money(-500) }).to eq("\u2066-#{helper.plain_money(500)}\u2069")
  end

  it "ties a sign the page adds, and marks a number only once" do
    expect(ar { helper.with_sign("+", "5.00") }).to eq("\u2066+5.00\u2069")
    expect(ar { helper.with_sign("", helper.format_amount(-500)) }).to eq("\u2066-5.00\u2069")
    expect(en { helper.with_sign("−", "5.00") }).to eq("−5.00")
  end

  it "leaves files with bare characters" do
    expect(ar { helper.plain_amount(-500) }).to eq("-5.00")
  end
end
