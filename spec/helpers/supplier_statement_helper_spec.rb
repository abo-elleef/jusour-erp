# frozen_string_literal: true

require "rails_helper"

RSpec.describe SupplierStatementHelper, type: :helper do
  def text(cents, locale)
    I18n.with_locale(locale) { Nokogiri::HTML.fragment(helper.supplier_balance(cents)).text }
  end

  it "shows what we owe as negative and money paid ahead as positive" do
    expect(text(1_000_000, :ar)).to eq("-10,000.00")
    expect(text(-200_000, :ar)).to eq("2,000.00")
    expect(text(1_000_000, :en)).to eq("-10,000.00")
    expect(text(-200_000, :en)).to eq("2,000.00")
  end

  it "shows a settled balance with no sign" do
    expect(text(0, :en)).to eq("0.00")
  end

  it "keeps the number in one piece inside a sentence" do
    expect(I18n.with_locale(:en) { helper.supplier_balance_text(500) }).to eq("\u2066-5.00\u2069")
  end

  it "flips only a supplier's payable among the treasuries" do
    expect(I18n.with_locale(:en) { helper.treasury_balance("customer_ar", 500) }).to eq("5.00")
    expect(I18n.with_locale(:en) { helper.treasury_balance("supplier_ap", 500) }).to include("-5.00")
  end
end
