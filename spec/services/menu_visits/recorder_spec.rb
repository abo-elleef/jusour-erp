# frozen_string_literal: true

require "rails_helper"

RSpec.describe MenuVisits::Recorder do
  let(:company) { create(:company) }
  let(:branch) { online_branch(company) }
  let(:noon) { Time.zone.local(2026, 12, 10, 12) }

  before { Current.company = company }

  def record(step, at: noon, visitor: "v1", location: branch, agent: "Mozilla/5.0 (iPhone)")
    described_class.call(location: location, visitor_id: visitor, step: step, now: at, user_agent: agent)
  end

  it "keeps one visit while the visitor is active and never moves it back a step" do
    visit = record("menu")
    record("checkout", at: noon + 20.minutes)
    record("item", at: noon + 45.minutes)

    expect(MenuVisit.count).to eq(1)
    expect(visit.reload).to have_attributes(furthest_step: 3, started_at: noon, last_seen_at: noon + 45.minutes)
  end

  it "starts a new visit after 30 quiet minutes, on another branch and for another visitor" do
    record("menu")
    record("menu", at: noon + 31.minutes)
    record("menu", visitor: "v2")
    record("menu", location: online_branch(company))
    expect(MenuVisit.count).to eq(4)
  end

  it "remembers whether online ordering was open" do
    branch.update!(online_ordering_enabled: false)
    expect(record("menu")).not_to be_ordering_open
    branch.update!(online_ordering_enabled: true)
    expect(record("menu", at: noon + 1.minute)).to be_ordering_open
  end

  it "does not count bots, but counts Cubot phones" do
    ["", "Googlebot/2.1", "facebookexternalhit/1.1", "HeadlessChrome/120"].each { |agent| expect(record("menu", agent: agent)).to be_nil }
    expect(record("menu", agent: "Mozilla/5.0 (Linux; Android 11; CUBOT NOTE 20)")).to be_present
  end

  it "does not open a manual branch's business day" do
    branch.update!(business_day_mode: "manual")
    expect { record("menu") }.not_to change(LocationOperatingDay, :count)
  end
end

RSpec.describe MenuVisits::Source do
  def source(**args) = described_class.call(own_host: "pos.example.com", **args)

  it "reads the link tag, then the referrer, then the app" do
    expect(source(tag: "QR", referrer: "https://www.google.com/")).to eq("qr")
    expect(source(tag: "ig")).to eq("instagram")
    expect(source(tag: "newsletter")).to eq("other")
    expect(source(referrer: "https://l.facebook.com/")).to eq("facebook")
    expect(source(referrer: "https://www.google.com.eg/")).to eq("google")
    expect(source(referrer: "https://notfacebook.com/")).to eq("other")
    expect(source(user_agent: "Mozilla/5.0 Instagram 300.0")).to eq("instagram")
    expect(source(referrer: "https://pos.example.com/m/x")).to eq("direct")
    expect(source(referrer: "not a url")).to eq("direct")
  end
end
