# frozen_string_literal: true

require "rails_helper"

RSpec.describe DaySummaryMailer, type: :mailer do
  let(:company) { create(:company, name: "Saqr") }
  let(:owner) { create(:user, :owner, company: company, email: "owner@saqr.test") }
  let(:svc) { Accounting::DaySummaryService }
  let(:day) { Date.new(2026, 11, 27) }

  let(:result) do
    period = ->(date, net, orders) { svc::Period.new(date: date, net_cents: net, orders: orders, avg_ticket_cents: orders.zero? ? 0 : net / orders) }
    svc::Result.new(
      date: day, today: period.call(day, 12_000, 4), yesterday: period.call(day - 1, 10_000, 4),
      last_week: period.call(day - 7, 0, 0), branches: [], drawers: [],
      cashiers: [Accounting::SalesPerformanceService::CashierRow.new(name: "Sara", orders: 4, gross_cents: 12_000, net_cents: 12_000, discount_cents: 0, voids: 1, refunds: 0)],
      voids: { count: 1, cents: 1_500 }, refunds: { count: 0, cents: 0 },
      categories: [{ category: "Food", net_cents: 12_000 }], top_items: [{ name: "Burger", units_sold: 6, net_cents: 12_000 }],
      rising: [svc::Mover.new(name: "Burger", units: 6, last_week_units: 1)], falling: [],
      payments: [["cash", 12_000]], busiest_hour: { hour: 14, orders: 3, sales_cents: 9_000 }, open_orders: 2
    )
  end

  before { Current.company = company }

  around { |example| I18n.with_locale(:en) { example.run } }

  it "summarises the day with links to the pages behind each section" do
    mail = described_class.daily(owner, result)
    html = mail.html_part.body.to_s

    expect(mail.to).to eq(["owner@saqr.test"])
    expect(mail.subject).to include("Saqr", "Nov 27, 2026")
    expect(html).to include("+20%", "Best cashier: Sara", "1 void", "Burger", "14:00–15:00",
                            "2 orders from that day are still not completed")
    expect(html).to include("/admin/accounting/sales_reports?end_date=2026-11-27&amp;start_date=2026-11-27")
    expect(html).to include("tab=cashier", "tab=exceptions", "/admin/accounting/menu_trends")
  end

  it "carries a signed opt-out link for this email only" do
    text = described_class.daily(owner, result).text_part.body.to_s
    token = text[%r{/emails/day-summary/([^\s]+)}, 1]

    expect(User.find_signed(token, purpose: :day_summary_email)).to eq(owner)
    expect(User.find_signed(token, purpose: :menu_trends_digest)).to be_nil
  end

  it "writes Arabic for an Arabic company" do
    I18n.with_locale(:ar) do
      html = described_class.daily(owner, result).html_part.body.to_s
      expect(html).to include('dir="rtl"', "أفضل كاشير")
    end
  end
end
