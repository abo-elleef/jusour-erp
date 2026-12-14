# frozen_string_literal: true

module Loyalty
  class AwardPointsService
    def self.call(order)
      new(order).call
    end

    # The points an order earns: the one rule for awarding them and for telling a
    # guest what a claimed receipt is worth (receipts/_claim).
    def self.points_for(order)
      rate = Setting.get_int("loyalty_earn_rate", 1)
      dollars = (order.total_cents - order.tip_cents) / 100.0
      (dollars * rate).floor
    end

    def initialize(order)
      @order = order
    end

    def call
      return unless @order.customer

      points = self.class.points_for(@order)
      return if points <= 0

      @order.customer.loyalty_transactions.create!(
        order: @order,
        transaction_type: "earned",
        points: points,
        description: "Points earned on #{@order.order_number}"
      )
      @order.customer.increment!(:loyalty_points, points)
      @order.customer.increment!(:total_spent_cents, @order.total_cents - @order.tip_cents)
    end
  end
end
