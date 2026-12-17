# frozen_string_literal: true

module Promos
  # Keeps an order's "cheapest free" discounts in step with its items: one row per
  # line that has free pieces. Runs inside Order#recalculate_totals!, because any
  # change to any line can move the free piece to another one.
  #
  # Only while the items can still change. Once the order is placed or money
  # reaches it, the customer has been told a total, so the offer ending later (or
  # someone just opening the order) must not change it. A placed order reopened
  # for editing is judged by the offers that ran when it was placed. An offline
  # order keeps the discount its receipt was printed with.
  class SyncCheapestFree
    def self.call(order)
      new(order).call
    end

    def initialize(order)
      @order = order
    end

    def call
      return unless @order.items_editable? && @order.source != "offline" && @order.never_paid?

      offers = CheapestFreeOffer.active_at(@order.placed_at || Time.current).for_location(@order.location).ordered.to_a
      rows = @order.order_discounts.cheapest_free.to_a
      return if offers.empty? && rows.empty?

      free = offers.empty? ? {} : CheapestFree.call(lines, offers)
      save(rows, free)
      @order.order_discounts.reset
    end

    private

    def lines
      promo_item_ids = @order.order_discounts.where.not(order_item_id: nil).where(cheapest_free_offer_id: nil)
                             .pluck(:order_item_id).to_set
      @order.order_items.where.not(menu_item_id: nil).includes(:menu_item, :order_item_modifiers)
            .order(:created_at, :id).map do |item|
        CheapestFree::Line.new(key: item.id, menu_item_id: item.menu_item_id, category_id: item.menu_item.category_id, quantity: item.quantity,
                               unit_cents: item.unit_price_cents + item.modifier_total_cents,
                               on_promo: promo_item_ids.include?(item.id))
      end
    end

    def save(rows, free)
      by_item = rows.index_by(&:order_item_id)
      (rows - by_item.values_at(*free.keys).compact).each(&:destroy!)
      free.each do |item_id, part|
        row = by_item[item_id] || OrderDiscount.new(order: @order, order_item_id: item_id)
        row.update!(cheapest_free_offer: part.offer, amount_cents: part.amount_cents,
                    description: I18n.t("promos.order_discount_description", name: part.offer.name))
      end
    end
  end
end
