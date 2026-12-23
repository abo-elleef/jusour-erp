# frozen_string_literal: true

require "rails_helper"

RSpec.describe OnlineOrders::ExpectedTime do
  let(:company) { create(:company) }
  let(:branch) { online_branch(company) }
  let(:area) { branch.delivery_areas.create!(company: company, name: "Dokki", delivery_minutes: 15) }
  let(:times) { described_class.new(branch) }

  before { Current.company = company }

  def company_prep(min, max)
    CompanySetting.current_or_initialize.update!(online_prep_min_minutes: min, online_prep_max_minutes: max)
  end

  it "adds the area's minutes to the company's preparation time" do
    company_prep(30, 45)

    expect(times.for_area(area).to_a).to eq([45, 60])
    expect(times.for_pickup.to_a).to eq([30, 45])
  end

  it "uses the branch's own preparation time when it has one" do
    company_prep(30, 45)
    branch.update!(online_prep_min_minutes: 20, online_prep_max_minutes: 25)

    expect(times.for_area(area).to_a).to eq([35, 40])
  end

  it "gives no time when preparation or the area's minutes are missing" do
    expect(times.for_area(area)).to be_nil
    expect(times.for_pickup).to be_nil

    company_prep(30, 45)
    area.update!(delivery_minutes: nil)
    expect(described_class.new(branch).for_area(area)).to be_nil
  end

  it "refuses half a range or one that runs backwards" do
    branch.online_prep_min_minutes = 30
    expect(branch).not_to be_valid

    branch.online_prep_max_minutes = 20
    expect(branch).not_to be_valid

    branch.online_prep_max_minutes = 30
    expect(branch).to be_valid
  end
end
