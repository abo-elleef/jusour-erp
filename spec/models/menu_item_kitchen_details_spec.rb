# frozen_string_literal: true

require "rails_helper"

RSpec.describe MenuItem, "kitchen details" do
  let(:company) { create(:company) }

  before { Current.company = company }

  it "stores one tidy line, and blank as nil" do
    item = create(:menu_item, company: company, kitchen_details: "  1 beef\n + coleslaw  ")
    expect(item.kitchen_details).to eq("1 beef + coleslaw")

    item.update!(kitchen_details: "   ")
    expect(item.kitchen_details).to be_nil
  end

  it "caps the length so a ticket line stays short" do
    item = build(:menu_item, company: company, kitchen_details: "x" * (MenuItem::KITCHEN_DETAILS_MAX + 1))
    expect(item).not_to be_valid
    expect(item.errors[:kitchen_details]).to be_present
  end
end
