# frozen_string_literal: true

require "rails_helper"

RSpec.describe MenuTrendsMailer, type: :mailer do
  let(:company) { create(:company, name: "Saqr") }
  let(:owner) { create(:user, :owner, company: company, email: "owner@saqr.test") }
  let(:svc) { Accounting::MenuItemTrendsService }

  def row(name, bucket, units:, per_day:, baseline_per_day:, mix:, baseline_mix:)
    svc::Row.new(name: name, bucket: bucket, units: units, per_day: per_day, baseline_per_day: baseline_per_day,
                 mix_pct: mix, baseline_mix_pct: baseline_mix, baseline_units: 1, so_far_units: 0)
  end

  def result(rows, warm_up: false)
    counts = svc::BUCKETS.index_with { |b| rows.count { |r| r.bucket == b } }
    svc::Result.new(rows: rows, counts: counts, current_range: Date.new(2026, 11, 21)..Date.new(2026, 11, 27),
                    warm_up: warm_up, baseline_periods_with_sales: 2)
  end

  let(:rows) do
    [row("Burger", "rising", units: 60, per_day: 60.0, baseline_per_day: 20.0, mix: 75.0, baseline_mix: 50.0),
     row("Tea", "declining", units: 5, per_day: 5.0, baseline_per_day: 20.0, mix: 6.0, baseline_mix: 50.0),
     row("Salad", "no_sales", units: 0, per_day: 0.0, baseline_per_day: 0.0, mix: 0.0, baseline_mix: 0.0)]
  end

  before { Current.company = company }

  around { |example| I18n.with_locale(:en) { example.run } }

  context "with a full week" do
    let(:mail) { described_class.weekly_digest(owner, result(rows)) }

    it "lists the movers with their change, the items not selling and the report link" do
      html = mail.html_part.body.to_s

      expect(mail.to).to eq(["owner@saqr.test"])
      expect(html).to include("Burger", "+50%", "Tea", "-88%", "Salad")
      expect(html).to include("/admin/accounting/menu_trends")
      expect(mail.text_part.body.to_s).to include("Burger: 20.0 -> 60.0 a day (+50%)")
    end

    it "links to an opt-out page that works for this owner only" do
      token = mail.text_part.body.to_s[%r{/emails/menu-trends/([^\s]+)}, 1]

      expect(User.find_signed(token, purpose: :menu_trends_digest)).to eq(owner)
    end
  end

  context "when the report is still warming up" do
    let(:mail) { described_class.weekly_digest(owner, result(rows.map { |r| r.dup.tap { |x| x.bucket = nil if x.units.positive? } }, warm_up: true)) }

    it "lists the best sellers instead of trends" do
      text = mail.text_part.body.to_s

      expect(text).to include("Best sellers this week", "- Burger: 60 sold", "you have 2")
      expect(text).not_to include("Rising")
    end
  end
end
