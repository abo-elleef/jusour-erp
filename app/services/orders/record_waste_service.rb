# frozen_string_literal: true

module Orders
  # Books a voided order's ingredients as waste: the food was made, came back and
  # can't be sold again. Runs after the cancel, which has already put a completed
  # order's stock back, so the stock ends where the kitchen left it and the loss
  # shows in the waste figures. An order voided before it was completed never drew
  # its stock down, so this is what takes it out.
  class RecordWasteService
    def self.call(order, user:)
      new(order, user: user).call
    end

    def initialize(order, user:)
      @order = order
      @user = user
    end

    def call
      UndoCompletionService.new(@order, user: @user).ingredient_totals.each do |ingredient, quantity|
        next if quantity.zero?

        StockAdjustment.create!(
          ingredient: ingredient,
          user: @user,
          location: @order.location,
          quantity_delta: -quantity,
          adjustment_type: "waste_spoilage",
          maintain_batches: true,
          source: @order,
          reason_notes: "Voided Order #{@order.order_number} — food wasted"
        )
      end
    end
  end
end
