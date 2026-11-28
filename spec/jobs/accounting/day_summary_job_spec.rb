# frozen_string_literal: true

require "rails_helper"

RSpec.describe Accounting::DaySummaryJob, type: :job do
  include ActiveSupport::Testing::TimeHelpers

  let(:company) { create(:company, name: "Saqr", timezone: "Cairo", locale: "en") }
  let(:north) { create(:location, company: company, name: "North") }
  let(:south) { create(:location, company: company, name: "South") }
  let(:cashier) { create(:user, company: company, name: "Sara") }
  let!(:owner) { create(:user, :owner, company: company, email: "owner@saqr.test") }
  let(:burger) { create(:menu_item, company: company, name: "Burger") }
  let(:day) { Date.new(2026, 11, 27) }

  def sell(units, at:)
    order = create(:order, user: cashier, company: company, location: at, status: "completed", business_date: day,
                           subtotal_cents: units * 1000, total_cents: units * 1000)
    create(:order_item, order: order, menu_item: burger, quantity: units, unit_price_cents: 1000)
  end

  def deliveries = ActionMailer::Base.deliveries

  before do
    Current.company = company
    deliveries.clear
  end

  describe "#perform" do
    before do
      sell(3, at: north)
      sell(4, at: south)
    end

    it "emails owners and managers who have not turned it off, and nobody else" do
      create(:user, :manager, company: company, email: "manager@saqr.test")
      create(:user, :owner, company: company, active: false)
      create(:user, :owner, company: company, day_summary_email: false)
      create(:user, company: company, role: "accountant")

      described_class.perform_now(company.id, day.iso8601)

      expect(deliveries.map(&:to).flatten).to contain_exactly("owner@saqr.test", "manager@saqr.test")
      mail = deliveries.find { |m| m.to == ["owner@saqr.test"] }
      expect(mail.subject).to start_with("Saqr: Nov 27, 2026")
      expect(mail.html_part.body.to_s).to include("Sara", "North", "South", "start_date=2026-11-27")
    end

    it "shows a manager limited to one branch only that branch" do
      manager = create(:user, :manager, company: company, email: "north@saqr.test", all_locations: false)
      manager.locations << north

      described_class.perform_now(company.id, day.iso8601)

      body = deliveries.find { |m| m.to == ["north@saqr.test"] }.html_part.body.to_s
      expect(body).to include("your branches", "30.00")
      expect(body).not_to include("70.00")
    end

    it "sends nothing to a manager with no branches" do
      create(:user, :manager, company: company, email: "none@saqr.test", all_locations: false)

      described_class.perform_now(company.id, day.iso8601)

      expect(deliveries.map(&:to).flatten).not_to include("none@saqr.test")
    end
  end

  it "sends nothing about a day with no sales and no drawers" do
    described_class.perform_now(company.id, day.iso8601)

    expect(deliveries).to be_empty
  end

  describe ".enqueue_due" do
    let(:noon) { Time.find_zone("Cairo").local(2026, 11, 28, 12, 5) }

    before { company.update!(feature_overrides: { "menu" => true }) unless company.feature_enabled?(:menu) }

    it "queues each company once, after noon its own time, for yesterday" do
      ours = ->(date) { have_enqueued_job(described_class).with(company.id, date) }

      expect { described_class.enqueue_due(now: noon - 1.hour) }.not_to ours.call("2026-11-27")
      expect { described_class.enqueue_due(now: noon) }.to ours.call("2026-11-27")
      expect(company.reload.day_summary_sent_on).to eq(day)

      expect { described_class.enqueue_due(now: noon + 2.hours) }.not_to ours.call("2026-11-27")
      expect { described_class.enqueue_due(now: noon + 1.day) }.to ours.call("2026-11-28")
    end
  end
end
