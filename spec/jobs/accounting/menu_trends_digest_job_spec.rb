# frozen_string_literal: true

require "rails_helper"

RSpec.describe Accounting::MenuTrendsDigestJob, type: :job do
  include ActiveSupport::Testing::TimeHelpers

  let(:company) { create(:company, name: "Saqr", timezone: "Cairo", locale: "en") }
  let(:branch) { create(:location, company: company) }
  let(:cashier) { create(:user, company: company) }
  let!(:owner) { create(:user, :owner, company: company, email: "owner@saqr.test") }
  let(:burger) { create(:menu_item, company: company, name: "Burger") }
  let(:fries) { create(:menu_item, company: company, name: "Fries") }

  # Saturday 28 Nov: the week judged is 21–27 Nov.
  let(:saturday) { Time.find_zone("Cairo").local(2026, 11, 28, 7) }

  def sell(item, units, on:)
    order = create(:order, user: cashier, company: company, location: branch, status: "completed", business_date: on)
    create(:order_item, order: order, menu_item: item, quantity: units, unit_price_cents: 1000)
  end

  def deliveries = ActionMailer::Base.deliveries

  before do
    Current.company = company
    deliveries.clear
    [Date.new(2026, 10, 26), Date.new(2026, 11, 2), Date.new(2026, 11, 9), Date.new(2026, 11, 16)].each do |day|
      sell(burger, 20, on: day)
      sell(fries, 20, on: day)
    end
    sell(burger, 60, on: Date.new(2026, 11, 23))
    sell(fries, 20, on: Date.new(2026, 11, 23))
  end

  before { travel_to(saturday) }
  after { travel_back }

  describe "#perform" do
    it "emails each active owner who has not turned it off, and nobody else" do
      create(:user, :owner, company: company, active: false)
      create(:user, :owner, company: company, menu_trends_digest: false)
      create(:user, company: company, role: "manager")

      described_class.perform_now(company.id)

      expect(deliveries.map(&:to)).to eq([["owner@saqr.test"]])
      mail = deliveries.first
      expect(mail.subject).to eq("Saqr: menu trends for Nov 21 – Nov 27")
      expect(mail.html_part.body.to_s).to include("Burger", "+")
    end

    it "writes in the company's language" do
      company.update!(locale: "ar")

      described_class.perform_now(company.id)

      expect(deliveries.first.subject).to start_with("Saqr: اتجاهات القائمة")
    end

    it "sends nothing when no item sold in the week" do
      OrderItem.joins(:order).where(orders: { business_date: Date.new(2026, 11, 23) }).delete_all

      described_class.perform_now(company.id)

      expect(deliveries).to be_empty
    end
  end

  describe ".enqueue_due" do
    let!(:no_menu) { create(:company, timezone: "Cairo", feature_overrides: { "menu" => false }) }

    it "queues companies with the menu whose week starts today in their time zone" do
      expect { described_class.enqueue_due }.to have_enqueued_job(described_class).with(company.id)
      expect { described_class.enqueue_due }.not_to have_enqueued_job(described_class).with(no_menu.id)
    end

    it "queues nothing on other days unless forced" do
      travel_to(saturday + 1.day)

      expect { described_class.enqueue_due }.not_to have_enqueued_job(described_class).with(company.id)
      expect { described_class.enqueue_due(force: true) }.to have_enqueued_job(described_class).with(company.id)
    end
  end
end
