# frozen_string_literal: true

require "rails_helper"

# "Balance after" on a treasury is worked out in date order when the page is
# read, not taken from balance_after_cents (which is the balance at the moment
# a row was entered). A back-dated row must slot in at its own date and move
# every later balance, and a filtered range or later page must still start
# from the true balance carried in from earlier rows.
RSpec.describe "Treasury running balance", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { create(:company) }
  let(:owner) { create(:user, :owner, company: company) }
  let!(:treasury) do
    Treasury.create!(name: "Main Cash", treasury_type: "cash_drawer",
      balance_cents: 1_000_00, opening_balance_cents: 1_000_00, company: company)
  end

  before { Current.company = company }

  # Entered in this order; the stored balance_after_cents follows entry order,
  # which is exactly what goes wrong once a row is back-dated.
  def enter(amount_cents, on:, description:)
    treasury.update_columns(balance_cents: treasury.balance_cents + amount_cents)
    TreasuryTransaction.create!(
      treasury: treasury, user: owner, amount_cents: amount_cents,
      kind: amount_cents.positive? ? "income" : "expense",
      description: description, occurred_on: on,
      balance_after_cents: treasury.balance_cents, company: company
    )
  end

  let!(:sale)      { enter(200_00, on: Date.new(2026, 12, 10), description: "sale") }
  let!(:transfer)  { enter(500_00, on: Date.new(2026, 12, 12), description: "transfer") }
  let!(:backdated) { enter(-50_00, on: Date.new(2026, 12, 9), description: "backdated") }

  describe "Treasury#transactions_with_running_balance" do
    it "accumulates from the opening balance in date order, not entry order" do
      rows = treasury.transactions_with_running_balance.ledger_oldest_first.to_a

      expect(rows.map(&:description)).to eq(%w[backdated sale transfer])
      expect(rows.map(&:running_balance_cents)).to eq([950_00, 1_150_00, 1_650_00])
      # The stored value for the back-dated row is the balance when it was entered.
      expect(backdated.balance_after_cents).to eq(1_650_00)
    end

    it "keeps the carried-in balance when the range starts after earlier rows" do
      rows = treasury.transactions_with_running_balance
        .on_date_range(Date.new(2026, 12, 10), Date.new(2026, 12, 12))
        .ledger_newest_first.to_a

      expect(rows.map(&:description)).to eq(%w[transfer sale])
      expect(rows.map(&:running_balance_cents)).to eq([1_650_00, 1_150_00])
    end

    it "only counts this treasury's rows" do
      other = Treasury.create!(name: "Other", treasury_type: "cash_drawer",
        balance_cents: 0, opening_balance_cents: 0, company: company)
      TreasuryTransaction.create!(treasury: other, user: owner, amount_cents: 9_999_00, kind: "income",
        description: "elsewhere", occurred_on: Date.new(2026, 12, 1), balance_after_cents: 9_999_00, company: company)

      expect(treasury.transactions_with_running_balance.ledger_oldest_first.map(&:running_balance_cents))
        .to eq([950_00, 1_150_00, 1_650_00])
    end

    it "breaks same-day ties by entry time, matching the list order" do
      later_same_day = enter(-30_00, on: Date.new(2026, 12, 10), description: "same day later")

      rows = treasury.transactions_with_running_balance.ledger_newest_first.to_a
      expect(rows.map(&:description)).to eq(["transfer", "same day later", "sale", "backdated"])
      expect(rows.map(&:running_balance_cents)).to eq([1_620_00, 1_120_00, 1_150_00, 950_00])
      expect(later_same_day.id).to be_present
    end
  end

  describe "treasury page" do
    before { sign_in owner }

    let(:range) { { start_date: "2026-12-01", end_date: "2026-12-31" } }
    def money(cents) = ApplicationController.helpers.format_amount(cents)

    it "shows the date-order balance on each row" do
      get admin_accounting_treasury_path(treasury, **range)

      expect(response).to have_http_status(:ok)
      doc = Nokogiri::HTML(response.body)
      balances = doc.css("tbody tr").map { |tr| tr.css("td")[4]&.text&.strip }.compact
      expect(balances).to eq([money(1_650_00), money(1_150_00), money(950_00)])
    end

    it "carries the earlier balance into a grouped week" do
      # Week Sat 5 Dec → Fri 11 Dec: the 12 Dec transfer is in the next week.
      get admin_accounting_treasury_path(treasury, group_by: "day", week: "2026-12-05", **range)

      doc = Nokogiri::HTML(response.body)
      balances = doc.css("tbody tr").map { |tr| tr.css("td")[4]&.text&.strip }.compact
      expect(balances).to eq([money(1_150_00), money(950_00)])
    end

    it "exports the date-order balance to CSV" do
      get admin_accounting_treasury_path(treasury, format: :csv, **range)

      csv = CSV.parse(response.body, headers: true)
      expect(csv.map { |r| r[4] }).to eq(%w[1650.0 1150.0 950.0])
    end
  end
end
