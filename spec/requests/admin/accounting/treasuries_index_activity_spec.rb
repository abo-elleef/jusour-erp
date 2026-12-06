# frozen_string_literal: true

require "rails_helper"

# Treasuries list: in / out this month and last movement per row, all from one
# grouped query so the page cost does not grow with the number of treasuries.
RSpec.describe "Treasuries index activity columns", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { create(:company) }
  let(:owner) { create(:user, :owner, company: company) }

  before do
    Current.company = company
    sign_in owner
  end

  def drawer(name)
    Treasury.create!(name: name, treasury_type: "cash_drawer", balance_cents: 0, opening_balance_cents: 0, company: company)
  end

  def move(treasury, cents, on)
    TreasuryTransaction.create!(company: company, treasury: treasury, user: owner, amount_cents: cents, kind: cents.positive? ? "income" : "expense",
                                description: "Move", occurred_on: on, balance_after_cents: 0)
  end

  def activity_row(name)
    Nokogiri::HTML(response.body).css("tbody tr").find { |tr| tr.text.include?(name) }.css("td").map { |td| td.text.squish }
  end

  def foot
    Nokogiri::HTML(response.body).css("tfoot td").map { |td| td.text.squish }
  end

  it "shows this month's in, out and the last movement date, with totals" do
    till = drawer("Till A")
    other = drawer("Till B")
    month_start = Date.current.beginning_of_month
    move(till, 300_00, month_start)
    move(till, -120_00, month_start)
    move(till, 999_00, month_start - 1.day) # last month: not counted in / out
    move(other, 50_00, month_start)

    get admin_accounting_treasuries_path(type: "cash_drawer")

    cells = activity_row("Till A")
    expect(cells[2]).to eq("300.00")
    expect(cells[3]).to eq("120.00")
    expect(cells[4]).to eq(I18n.l(month_start, format: :long))
    expect(foot[2]).to eq("350.00")
    expect(foot[3]).to eq("120.00")
  end

  it "counts the as-of date's month only up to that date" do
    till = drawer("Till A")
    as_of = Date.current.beginning_of_month - 1.month + 9.days
    move(till, 40_00, as_of)
    move(till, 70_00, as_of + 1.day) # after the as-of date

    get admin_accounting_treasuries_path(type: "cash_drawer", as_of_date: as_of)

    cells = activity_row("Till A")
    expect(cells[2]).to eq("40.00")
    expect(cells[4]).to eq(I18n.l(as_of, format: :long))
  end

  it "shows no movement for an untouched treasury" do
    drawer("Quiet till")
    get admin_accounting_treasuries_path(type: "cash_drawer")
    expect(activity_row("Quiet till")[4]).to eq(I18n.t("accounting.treasuries.no_movement"))
  end

  it "does not add queries per treasury" do
    count_queries = lambda do
      count = 0
      subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") do |*, payload|
        count += 1 unless payload[:name] == "SCHEMA" || payload[:cached]
      end
      get admin_accounting_treasuries_path(type: "cash_drawer")
      ActiveSupport::Notifications.unsubscribe(subscriber)
      count
    end

    move(drawer("Till 1"), 10_00, Date.current)
    count_queries.call # warm-up
    one = count_queries.call
    5.times { |i| move(drawer("Till #{i + 2}"), 10_00, Date.current) }
    expect(count_queries.call).to eq(one)
  end
end
