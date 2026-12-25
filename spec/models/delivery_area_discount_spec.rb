# frozen_string_literal: true

require "rails_helper"

RSpec.describe DeliveryArea, "discount" do
  let(:company) { create(:company) }
  let(:branch) { create(:location, company: company) }

  before { Current.company = company }

  def area(attrs = {})
    described_class.new({ location: branch, name: "Maadi", fee_cents: 3000 }.merge(attrs))
  end

  it "charges the standard fee without an offer" do
    expect(area).to have_attributes(charged_fee_cents: 3000, fee_discount_cents: 0, discount_status: nil)
  end

  it "takes a percentage off, to the nearest pound" do
    expect(area(discount_type: "percentage", discount_value: 50).charged_fee_cents).to eq(1500)
    expect(area(discount_type: "percentage", discount_value: 15).charged_fee_cents).to eq(2600) # 25.50
    expect(area(discount_type: "percentage", discount_value: 100).charged_fee_cents).to eq(0)
  end

  it "never rounds a percentage above the standard fee" do
    expect(area(fee_cents: 1790, discount_type: "percentage", discount_value: 1).charged_fee_cents).to eq(1790)
  end

  it "takes an amount off, down to free" do
    expect(area(discount_type: "fixed_amount", discount_value: "12.50")).to have_attributes(charged_fee_cents: 1750, fee_discount_cents: 1250)
    expect(area(discount_type: "fixed_amount", discount_value: 40)).to have_attributes(charged_fee_cents: 0, fee_discount_cents: 3000)
  end

  it "applies only inside its period, open-ended when a side is blank" do
    now = Time.current
    offer = area(discount_type: "fixed_amount", discount_value: 10, discount_starts_at: now, discount_ends_at: now + 1.day)
    expect(offer.charged_fee_cents(now - 1.minute)).to eq(3000)
    expect(offer.charged_fee_cents(now + 1.hour)).to eq(2000)
    expect(offer.charged_fee_cents(now + 2.days)).to eq(3000)
    expect([now - 1.minute, now + 1.hour, now + 2.days].map { |at| offer.discount_status(at) }).to eq(%i[scheduled running ended])
    offer.discount_ends_at = nil
    expect(offer.charged_fee_cents(now + 1.year)).to eq(2000)
  end

  it "refuses values that make no sense" do
    [["percentage", 0], ["percentage", 101], ["percentage", "abc"], ["percentage", nil],
     ["fixed_amount", -5], ["fixed_amount", "0.001"], ["fixed_amount", "99999999999"], ["other", 5]].each do |type, value|
      expect(area(discount_type: type, discount_value: value)).not_to be_valid, "#{type} #{value.inspect}"
    end
    now = Time.current
    expect(area(discount_type: "percentage", discount_value: 5, discount_starts_at: now, discount_ends_at: now)).not_to be_valid
  end

  it "clears the rest when the type is blank" do
    offer = area(discount_type: "", discount_value: 20, discount_ends_at: 1.day.from_now)
    offer.save!
    expect(offer.reload).to have_attributes(discount_type: nil, discount_value: nil, discount_ends_at: nil)
  end
end
