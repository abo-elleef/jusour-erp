# frozen_string_literal: true

require "rails_helper"

RSpec.describe Inventory::LowStockAlert do
  let(:ingredient) { create(:ingredient, quantity_on_hand: 8, reorder_threshold: 10) }

  describe ".crossed?" do
    it "is true for the drop that takes stock from above the level to at or below it" do
      expect(described_class.crossed?(ingredient, 12)).to be(true)
    end

    it "is true when the drop lands exactly on the level" do
      ingredient.update_column(:quantity_on_hand, 10)
      expect(described_class.crossed?(ingredient, 11)).to be(true)
    end

    it "is false while stock was already at or below the level" do
      expect(described_class.crossed?(ingredient, 10)).to be(false)
      expect(described_class.crossed?(ingredient, 9)).to be(false)
    end

    it "is false when stock is still above the level" do
      ingredient.update_column(:quantity_on_hand, 11)
      expect(described_class.crossed?(ingredient, 20)).to be(false)
    end

    it "with no threshold set, is true only for the drop that runs it out" do
      ingredient.update_columns(reorder_threshold: 0, quantity_on_hand: -3)
      expect(described_class.crossed?(ingredient, 2)).to be(true)
      expect(described_class.crossed?(ingredient, 0)).to be(false)
      expect(described_class.crossed?(ingredient, -1)).to be(false)
    end

    it "is false without a previous on-hand" do
      expect(described_class.crossed?(ingredient, nil)).to be(false)
    end
  end

  describe ".after_drop" do
    it "queues the alert only on the crossing" do
      expect { described_class.after_drop(ingredient, 12) }
        .to have_enqueued_job(Inventory::CheckLowStockJob).with(ingredient.id)
      expect { described_class.after_drop(ingredient, 9) }
        .not_to have_enqueued_job(Inventory::CheckLowStockJob)
    end
  end
end
