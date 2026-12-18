# frozen_string_literal: true

require "rails_helper"

RSpec.describe Notification do
  let(:company) { create(:company) }
  let!(:owner) { create(:user, :owner, company: company) }

  before { Current.company = company }

  def turn_off(key)
    CompanySetting.create!(company: company, notification_levels: { key => "none" })
  end

  describe ".deliver!" do
    def deliver(params)
      described_class.deliver!(recipient: owner, company: company, notification_type: "inventory", params: params)
    end

    it "creates the notification when the kind is on" do
      expect { deliver(message_key: "low_stock") }.to change(described_class, :count).by(1)
    end

    it "creates and pushes nothing when the kind is off, with symbol or string keys" do
      turn_off("low_stock")

      expect { expect(deliver(message_key: "low_stock")).to be_nil }.not_to have_enqueued_job(Notifications::BroadcastJob)
      expect(deliver("message_key" => "low_stock")).to be_nil
      expect(described_class.count).to eq(0)
    end

    it "reads the notification's company, even with no tenant set" do
      turn_off("low_stock")
      Current.company = nil

      expect(deliver(message_key: "low_stock")).to be_nil
    end
  end

  it "holds for a real sender, leaving other kinds alone" do
    turn_off("low_stock")

    Inventory::NotifyService.deliver_to_managers(message_key: "low_stock")
    Inventory::NotifyService.deliver_to_managers(message_key: "price_change")

    expect(described_class.pluck(Arel.sql("params->>'message_key'"))).to eq(["price_change"])
  end
end
