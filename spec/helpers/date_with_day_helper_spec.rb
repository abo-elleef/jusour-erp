# frozen_string_literal: true

require "rails_helper"

# The one way a date shows its weekday: the date as it always read, then the day.
RSpec.describe ApplicationHelper, type: :helper do
  let(:friday) { Date.new(2026, 12, 18) }

  def text(html) = Nokogiri::HTML.fragment(html).text

  it "puts the Arabic day after the unchanged date, muted and on one line" do
    I18n.with_locale(:ar) do
      html = helper.date_with_day(friday)
      expect(text(html)).to eq("18-12-2026 الجمعة")
      node = Nokogiri::HTML.fragment(html).at("span")
      expect(node["class"]).to include("whitespace-nowrap")
      expect(node.at("span").text).to eq("الجمعة")
      expect(node.at("span")["class"]).to include("text-xs", "text-gray-500")
    end
  end

  it "keeps the caller's format, in English too" do
    I18n.with_locale(:en) do
      expect(text(helper.date_with_day(friday, format: :long))).to eq("Dec 18, 2026 Fri")
      expect(text(helper.date_with_day(friday, format: "%d/%m/%Y"))).to eq("18/12/2026 Fri")
    end
  end

  it "gives bare text for sentences and charts" do
    I18n.with_locale(:ar) { expect(helper.date_with_day(friday, plain: true)).to eq("18-12-2026 الجمعة") }
  end

  it "reads a time's day in the app's time zone, the same day its date shows" do
    just_after_midnight = Time.zone.local(2026, 12, 19, 0, 30)
    expect(just_after_midnight.utc.to_date).to eq(friday)
    I18n.with_locale(:en) do
      expect(helper.date_with_day(just_after_midnight, format: "%d/%m", plain: true)).to eq("19/12 Sat")
    end
  end

  it "is nil without a date" do
    expect(helper.date_with_day(nil)).to be_nil
    expect(helper.date_with_day(nil, plain: true)).to be_nil
  end

  describe "#day_review_entered_at" do
    let(:window) { Time.zone.local(2026, 12, 18, 6)...Time.zone.local(2026, 12, 19, 6) }

    it "names the day only for a time outside the business day on the page" do
      I18n.with_locale(:en) do
        expect(text(helper.day_review_entered_at(Time.zone.local(2026, 12, 18, 13), window))).not_to include("Fri")
        expect(text(helper.day_review_entered_at(Time.zone.local(2026, 12, 20, 13), window))).to end_with("Sun")
      end
    end
  end
end
