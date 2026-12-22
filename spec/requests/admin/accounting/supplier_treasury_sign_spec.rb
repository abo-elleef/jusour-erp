# frozen_string_literal: true

require "rails_helper"

# A supplier's payable is stored positive = we owe, and shown the other way
# round (debit minus credit). Every figure on the treasury pages has to flip
# together, or the rows stop adding up to the balance.
RSpec.describe "Supplier payable on the treasury pages", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { create(:company) }
  let(:owner) { create(:user, :owner, company: company) }
  let(:supplier) { Supplier.create!(company: company, name: "Mill", lead_time_days: 1) }
  let(:treasury) { supplier.ap_treasury }

  before do
    Current.company = company
    sign_in owner
    row(10_000, "ap_invoice", "goods in")
    row(-4_000, "ap_payment", "paid")
    treasury.update!(balance_cents: 6_000)
  end

  def row(cents, kind, description)
    TreasuryTransaction.create!(treasury: treasury, user: owner, amount_cents: cents, kind: kind, company: company,
                                description: description, occurred_on: Date.current, balance_after_cents: 0)
  end

  def page_text = Nokogiri::HTML(response.body).text.squish

  it "flips the balance, the month's movements and the total on the list" do
    get admin_accounting_treasuries_path(type: "supplier_ap")

    cells = Nokogiri::HTML(response.body).css("tbody tr").first.css("td").map { |td| td.text.squish }
    expect(cells[1]).to start_with("-60.00")
    expect(cells[2..3]).to eq(["40.00", "100.00"])
    expect(Nokogiri::HTML(response.body).at_css("tfoot").text.squish).to include("-60.00")
  end

  it "sorts the list by the balance shown" do
    Supplier.create!(company: company, name: "Bakery", lead_time_days: 1).ap_treasury.update!(balance_cents: 1_000)

    get admin_accounting_treasuries_path(type: "supplier_ap", sort: "balance_cents", direction: "asc")

    names = Nokogiri::HTML(response.body).css("tbody tr td:first-child a").map { |a| a.text.squish }
    expect(names.map { |name| name[/Mill|Bakery/] }).to eq(%w[Mill Bakery])
  end

  it "flips the rows and running balance in both list styles" do
    [{}, { group_by: "day" }].each do |params|
      get admin_accounting_treasury_path(treasury, **params)
      expect(page_text).to include("-100.00", "+", "40.00", "-60.00")
    end
  end

  it "flips the CSV" do
    get admin_accounting_treasury_path(treasury, format: :csv)

    rows = CSV.parse(response.body.delete_prefix("\uFEFF"), headers: true).map(&:fields)
    expect(rows.map { |r| r[3..4] }).to eq([["+40.0", "-60.0"], ["-100.0", "-100.0"]])
  end

  it "leaves the stored balance alone" do
    get admin_accounting_treasury_path(treasury)
    expect(treasury.reload.balance_cents).to eq(6_000)
  end
end
