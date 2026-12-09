# frozen_string_literal: true

module Inventory
  # When a stock drop earns a low-stock alert: only the drop that takes an
  # ingredient from above its reorder threshold to at or below it. The drops
  # after that, while it stays low, send nothing.
  #
  # Before 2026-12, every sale of an ingredient that was already low sent a new
  # alert to every owner and manager. At SAQR that was ~7,000 notifications a
  # day, nearly all unread. Items that stay low are listed once a day instead,
  # by Inventory::LowStockDigestJob.
  #
  # previous_on_hand is the ingredient's quantity_on_hand read just before the
  # drop. Read it with Ingredient.where(id:).pick(:quantity_on_hand), not from
  # a loaded record that may be stale.
  module LowStockAlert
    def self.crossed?(ingredient, previous_on_hand)
      return false if previous_on_hand.nil? || ingredient.service?

      threshold = ingredient.reorder_threshold.to_d
      previous_on_hand.to_d > threshold && ingredient.quantity_on_hand.to_d <= threshold
    end

    # ingredient must carry the on-hand after the drop (reload it first).
    def self.after_drop(ingredient, previous_on_hand)
      return unless crossed?(ingredient, previous_on_hand)

      Inventory::CheckLowStockJob.perform_later(ingredient.id)
    end

    def self.on_hand_of(ingredient_or_id)
      id = ingredient_or_id.respond_to?(:id) ? ingredient_or_id.id : ingredient_or_id
      Ingredient.where(id: id).pick(:quantity_on_hand)
    end
  end
end
