# frozen_string_literal: true

require "rails_helper"

RSpec.describe Accounting::BalanceSheetService do
  let(:company) { Current.company }
  let(:user) { create(:user, :owner, company: company, wages_account_code: 2601) }
  let(:safe) do
    Treasury.create!(name: "Main safe", treasury_type: "safe", balance_cents: 0, opening_balance_cents: 0, company: company)
  end
  let(:supplier) { Supplier.create!(name: "Mill", lead_time_days: 1, company: company) }

  let(:cash) { [safe.to_account.code, safe.name, "asset", safe] }
  let(:payable) { [supplier.ap_treasury.to_account.code, supplier.name, "liability", supplier.ap_treasury] }
  let(:capital) { [3000, "Capital", "equity"] }
  let(:sales) { [4001, "Sales", "revenue"] }
  let(:rent) { [5005, "Rent", "expense"] }

  # Debits the first account and credits the second.
  def post!(date, debit, credit, cents)
    @seq = @seq.to_i + 1
    JournalEntry.create!(company: company, created_by: user, date: date, description: "Entry",
                         entry_number: "JE-B-#{@seq}",
                         lines_attributes: [[debit, cents, 0], [credit, 0, cents]].map { |(code, name, type, treasury), dr, cr|
                           { account_code: code, account_name: name, account_type: type,
                             debit_cents: dr, credit_cents: cr, treasury_id: treasury&.id }
                         })
  end

  def sheet(as_of = Date.new(2026, 11, 30)) = described_class.new(as_of: as_of)
  def amounts(lines) = lines.to_h { |line| [line.name, line.balance_cents] }

  it "reads assets, liabilities, capital and profit from the entries, and balances" do
    post!(Date.new(2026, 7, 15), cash, capital, 100_000)
    post!(Date.new(2026, 11, 5), cash, sales, 30_000)
    post!(Date.new(2026, 11, 9), rent, payable, 12_000)

    expect(amounts(sheet.current_asset_lines)).to eq("Main safe" => 130_000)
    expect(amounts(sheet.liability_lines)).to eq("Mill — AP" => 12_000)
    expect(sheet.equity_lines.map { |line| [line.code, line.balance_cents] }).to eq([[3000, 100_000], [nil, 18_000]])
    expect(sheet).to be_balanced
  end

  it "shows a past date as it stood then" do
    post!(Date.new(2026, 7, 15), cash, capital, 100_000)
    post!(Date.new(2026, 12, 2), cash, sales, 40_000)

    expect(sheet.total_assets_cents).to eq(100_000)
    expect(sheet(Date.new(2026, 12, 2)).total_assets_cents).to eq(140_000)
  end

  it "keeps the profit of earlier years apart from this year's" do
    post!(Date.new(2026, 11, 5), cash, sales, 30_000)
    post!(Date.new(2027, 1, 5), cash, sales, 7_000)

    now = sheet(Date.new(2027, 1, 31))
    expect([now.prior_years_profit_cents, now.current_year_profit_cents]).to eq([30_000, 7_000])
    expect(now.equity_lines.map(&:subtype)).to eq(%w[prior_years_profit current_year_profit])
    expect(now).to be_balanced
  end

  it "ignores a treasury balance that no entry explains" do
    post!(Date.new(2026, 7, 15), cash, capital, 100_000)
    safe.update_columns(balance_cents: 90_000)

    expect(sheet.total_assets_cents).to eq(100_000)
  end

  it "says so when an entry's two sides differ" do
    entry = post!(Date.new(2026, 11, 5), cash, sales, 30_000)
    entry.lines.find_by(account_code: 4001).update_columns(credit_cents: 29_000)

    expect(sheet).not_to be_balanced
  end

  it "adds employees into one line and drops accounts that net to zero" do
    first = [create(:user, company: company, wages_account_code: 2611).wages_account_code, "A", "liability"]
    second = [create(:user, company: company, wages_account_code: 2612).wages_account_code, "B", "liability"]
    post!(Date.new(2026, 11, 5), [5501, "Salaries", "expense"], first, 5_000)
    post!(Date.new(2026, 11, 5), second, cash, 2_000)
    post!(Date.new(2026, 11, 6), rent, payable, 900)
    post!(Date.new(2026, 11, 7), payable, cash, 900)

    lines = sheet.liability_lines
    expect(lines.map { |line| [line.code, line.balance_cents, line.ledger_key] }).to eq([[2500, 3_000, nil]])
  end

  it "lists fixed assets apart, under the asset type's name" do
    post!(Date.new(2026, 11, 5), [1600, "Equipment", "asset"], cash, 80_000)

    expect(amounts(sheet.non_current_asset_lines)).to eq(I18n.t("accounting.fixed_assets.types.equipment") => 80_000)
    expect(sheet.current_asset_lines.map(&:balance_cents)).to eq([-80_000])
  end
end
