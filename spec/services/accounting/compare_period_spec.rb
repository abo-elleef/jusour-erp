# frozen_string_literal: true

require "rails_helper"

RSpec.describe Accounting::ComparePeriod do
  def compare(from, to, **) = described_class.new(start_date: Date.parse(from), end_date: Date.parse(to), **)
  def dates(from, to) = Date.parse(from)..Date.parse(to)

  it "compares days inside a month with the same days of the month before" do
    period = compare("2026-12-01", "2026-12-23")
    expect(period.mode).to eq("last_month")
    expect(period.range).to eq(dates("2026-11-01", "2026-11-23"))
  end

  it "keeps whole months whole, whatever their length" do
    expect(compare("2026-11-01", "2026-11-30").range).to eq(dates("2026-10-01", "2026-10-31"))
    expect(compare("2026-03-01", "2026-03-31").range).to eq(dates("2026-02-01", "2026-02-28"))
    expect(compare("2026-10-01", "2026-12-31").range).to eq(dates("2026-07-01", "2026-09-30"))
  end

  it "compares a range across months with the same number of days just before it" do
    expect(compare("2026-11-20", "2026-12-04").range).to eq(dates("2026-11-05", "2026-11-19"))
  end

  it "goes back a year" do
    expect(compare("2026-12-01", "2026-12-23", mode: "last_year").range).to eq(dates("2025-12-01", "2025-12-23"))
  end

  it "takes any dates, in either order, and falls back without both" do
    custom = compare("2026-12-01", "2026-12-23", mode: "custom", custom_start: Date.new(2026, 8, 9), custom_end: Date.new(2026, 8, 1))
    expect(custom.range).to eq(dates("2026-08-01", "2026-08-09"))
    expect(compare("2026-12-01", "2026-12-23", mode: "custom", custom_start: Date.new(2026, 8, 9)).mode).to eq("last_month")
  end
end
