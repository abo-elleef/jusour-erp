# frozen_string_literal: true

module Promos
  # Which pieces the "cheapest free" offers mark down, and by how much. Plain arithmetic, no
  # database: the POS order and the self-order quote both use it, and the offline
  # register has the same rule in utils/cheapest_free.js.
  #
  #   - only menu items the offer covers count (its categories, less the items it
  #     leaves out); combos never do
  #   - a line already marked down by a promo doesn't count
  #   - a piece is worth its unit price with its size and extras
  #   - every full set marks down one piece: 6 pieces at set size 3 mark down the
  #     cheapest two of the six
  #   - the offer's percentage comes off each of those pieces (100 = free)
  class CheapestFree
    Line = Struct.new(:key, :menu_item_id, :category_id, :unit_cents, :quantity, :on_promo, keyword_init: true)
    Free = Struct.new(:offer, :quantity, :amount_cents, keyword_init: true)

    # { line key => Free }
    def self.call(lines, offers)
      offers.each_with_object({}) do |offer, result|
        eligible = lines.select do |line|
          !line.on_promo && line.unit_cents.positive? && offer.covers?(category_id: line.category_id, menu_item_id: line.menu_item_id)
        end
        left = eligible.sum(&:quantity) / offer.set_size
        eligible.sort_by.with_index { |line, index| [line.unit_cents, index] }.each do |line|
          break if left.zero?

          free = [line.quantity, left].min
          result[line.key] = Free.new(offer: offer, quantity: free, amount_cents: free * offer.discount_cents_for(line.unit_cents))
          left -= free
        end
      end
    end
  end
end
