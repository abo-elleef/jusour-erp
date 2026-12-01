# frozen_string_literal: true

require "rails_helper"

RSpec.describe StockTakeItem, ".large_count?" do
  it "flags a count more than #{StockTakeItem::LARGE_COUNT_FACTOR}x the balance" do
    expect(described_class.large_count?(25_000_000, 42_000)).to be(true)
    expect(described_class.large_count?(1176, 190)).to be(true)
    expect(described_class.large_count?(210_000, 42_000)).to be(false)
    expect(described_class.large_count?(2500, 42_000)).to be(false)
  end

  it "does not judge when the system has no stock" do
    expect(described_class.large_count?(5000, 0)).to be(false)
    expect(described_class.large_count?(5000, -3)).to be(false)
    expect(described_class.large_count?(5000, nil)).to be(false)
  end
end
