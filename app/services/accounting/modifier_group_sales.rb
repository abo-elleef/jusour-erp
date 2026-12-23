# frozen_string_literal: true

module Accounting
  # How often each option of a group was chosen in a period, beside the period
  # it is compared with. Counts exactly the orders the sales report counts.
  #
  # A choice counts once per item sold with it, or once per piece in a split
  # group (4 hot of 12). extra_cents is the option's own price on those sales,
  # as charged on the order, before any promo.
  class ModifierGroupSales
    Row = Data.define(:modifier, :count, :share_pct, :extra_cents, :previous_count, :previous_extra_cents) do
      def change = count - previous_count
    end

    def initialize(group:, range:, compare_range:, location_id: nil)
      @group = group
      @range = range
      @compare_range = compare_range
      @location_id = location_id
    end

    # Every option, never-picked ones included, most picked first.
    def rows
      @rows ||= begin
        now = figures(@range)
        before = figures(@compare_range)
        total = now.values.sum(&:first)
        @group.modifiers.map do |modifier|
          count, extra = now.fetch(modifier.id, [0, 0])
          previous_count, previous_extra = before.fetch(modifier.id, [0, 0])
          Row.new(modifier: modifier, count: count, share_pct: total.zero? ? 0 : count * 100.0 / total,
                  extra_cents: extra, previous_count: previous_count, previous_extra_cents: previous_extra)
        end.sort_by.with_index { |row, index| [-row.count, index] }
      end
    end

    def total
      @total ||= Row.new(modifier: nil, count: rows.sum(&:count), share_pct: 100, extra_cents: rows.sum(&:extra_cents),
                         previous_count: rows.sum(&:previous_count), previous_extra_cents: rows.sum(&:previous_extra_cents))
    end

    private

    # { modifier id => [times chosen, extra cents] }
    def figures(range)
      orders = SalesReportService.orders_scope(range.first, range.last, location_id: @location_id)
      OrderItemModifier.joins(:order_item)
        .where(modifier_id: @group.modifiers.map(&:id), order_items: { order_id: orders.select(:id) })
        .group(:modifier_id)
        .pluck(:modifier_id,
               Arel.sql("SUM(order_items.quantity * order_item_modifiers.quantity)"),
               Arel.sql("SUM(order_items.quantity * order_item_modifiers.quantity * order_item_modifiers.price_adjustment_cents)"))
        .to_h { |id, count, extra| [id, [count.to_i, extra.to_i]] }
    end
  end
end
