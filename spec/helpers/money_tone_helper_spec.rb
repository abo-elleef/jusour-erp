# frozen_string_literal: true

require "rails_helper"

RSpec.describe MoneyToneHelper, type: :helper do
  it "is green above zero, red below it and grey at zero" do
    expect(helper.money_tone(1)).to eq("text-green-700")
    expect(helper.money_tone(-1)).to eq("text-red-700")
    expect(helper.money_tone(0)).to eq("text-gray-500")
    expect(helper.money_tone(nil)).to eq("text-gray-500")
  end

  it "colours a supplier balance by the sign shown, not the one stored" do
    expect(helper.supplier_balance_tone(500)).to eq("text-red-700")
    expect(helper.supplier_balance_tone(-500)).to eq("text-green-700")
  end

  it "flips only a supplier's payable among the treasuries" do
    expect(helper.treasury_balance_tone("supplier_ap", 500)).to eq("text-red-700")
    expect(helper.treasury_balance_tone("customer_ar", 500)).to eq("text-green-700")
    expect(helper.treasury_balance_tone("safe", -500)).to eq("text-red-700")
  end

  it "keeps a liability black unless it is below zero" do
    expect(helper.liability_tone(500)).to eq("text-gray-900")
    expect(helper.liability_tone(-500)).to eq("text-red-700")
  end

  it "tints a panel to match its figure" do
    expect(helper.money_panel(-1)).to eq("border-red-200 bg-red-50")
    expect(helper.money_panel(1)).to eq("border-green-200 bg-green-50")
  end

  it "gives a statement's debit the positive colour and its credit the negative one" do
    expect(helper.debit_tone(500)).to eq(helper.money_tone(1))
    expect(helper.credit_tone(500)).to eq(helper.money_tone(-1))
    expect([helper.debit_tone(0), helper.credit_tone(0)]).to all(eq(helper.money_tone(0)))
  end
end
