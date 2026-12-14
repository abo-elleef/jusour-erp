# frozen_string_literal: true

require "rails_helper"

RSpec.describe CustomerActivity, type: :model do
  let(:company) { create(:company, business_type: "distribution") }

  before { Current.company = company }

  let(:customer) { create(:customer, company: company, name: "Alpha Clinic") }

  it "requires a note" do
    activity = described_class.new(customer: customer, activity_type: "call", note: " ")

    expect(activity).not_to be_valid
    expect(activity.errors[:note]).to be_present
  end

  it "accepts only the rep-logged types, the same ones a lead logs" do
    expect(described_class::LOGGABLE_TYPES).to eq(LeadActivity::LOGGABLE_TYPES)
    expect(described_class.new(customer: customer, activity_type: "stage_change", note: "x")).not_to be_valid
    expect(described_class.new(customer: customer, activity_type: "whatsapp", note: "x")).to be_valid
  end

  it "defaults occurred_at to now and lists newest first" do
    old = described_class.create!(customer: customer, activity_type: "note", note: "old", occurred_at: 2.days.ago)
    fresh = described_class.create!(customer: customer, activity_type: "call", note: "new")

    expect(fresh.occurred_at).to be_within(5.seconds).of(Time.current)
    expect(customer.customer_activities.recent).to eq([fresh, old])
  end

  describe "at-risk decisions" do
    def decision(**attrs)
      described_class.new(customer: customer, activity_type: described_class::DECISION_TYPE, **attrs)
    end

    it "needs a known outcome, a date for dated outcomes and a reason for lost" do
      expect(decision(outcome: "maybe")).not_to be_valid
      expect(decision(outcome: "paused")).not_to be_valid
      expect(decision(outcome: "paused", next_follow_up_on: Date.current + 7)).to be_valid
      expect(decision(outcome: "lost")).not_to be_valid
      expect(decision(outcome: "lost", lost_reason: "price")).to be_valid
    end

    it "needs a note when the lost reason is other" do
      expect(decision(outcome: "lost", lost_reason: "other")).not_to be_valid
      expect(decision(outcome: "lost", lost_reason: "other", note: "Owner retired")).to be_valid
    end

    it "refuses a past date and a reason on a non-lost outcome" do
      expect(decision(outcome: "will_order_again", next_follow_up_on: Date.current - 1)).not_to be_valid
      expect(decision(outcome: "paused", next_follow_up_on: Date.current + 1, lost_reason: "price")).not_to be_valid
    end

    it "never carries an outcome on a contact" do
      expect(described_class.new(customer: customer, activity_type: "call", note: "x", outcome: "lost")).not_to be_valid
    end

    it "moves the follow-up to the decision date, or clears it when lost" do
      decision(outcome: "will_order_again", next_follow_up_on: Date.current + 10).save!
      expect(customer.reload.next_follow_up_at).to eq(Date.current + 10)

      decision(outcome: "lost", lost_reason: "price").save!
      expect(customer.reload.next_follow_up_at).to be_nil
    end
  end
end
