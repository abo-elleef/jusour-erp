# frozen_string_literal: true

module Inventory
  # Turns a stock item into a service item (see Ingredient::ITEM_TYPES).
  #
  # Whatever balance it still shows was never real goods — delivery, a tax line,
  # design work received into stock by mistake — so each branch's balance is
  # written off with one movement that names the conversion, keeping the stock
  # ledger able to explain itself. The emptied branch rows are then removed, so
  # nothing that lists stock by branch (stock takes, count sheets, branch stock)
  # offers the item again. Past invoices keep their journal entries; an invoice
  # edited afterwards re-posts with the item on its expense account.
  #
  # Refused while a recipe, manufacturing template, transfer template or
  # storefront listing still uses the item: those would draw it from stock.
  class ConvertToServiceItem
    class Error < StandardError; end

    def self.call!(ingredient:, user:, expense_category:)
      new(ingredient, user, expense_category).call!
    end

    def initialize(ingredient, user, expense_category)
      @ingredient = ingredient
      @user = user
      @expense_category = expense_category
    end

    def call!
      raise Error, I18n.t("inventory.ingredients.service.already") if @ingredient.service?

      blockers = @ingredient.service_blockers
      raise Error, blockers.to_sentence if blockers.any?

      ActiveRecord::Base.transaction do
        @ingredient.lock!
        write_off_balances!
        @ingredient.ingredient_locations.reload.destroy_all
        @ingredient.update!(item_type: "service", expense_category: @expense_category,
                            reorder_threshold: 0, max_quantity: 0)
      end
      @ingredient
    rescue ActiveRecord::RecordInvalid => e
      raise Error, e.record.errors.full_messages.to_sentence
    end

    private

    def write_off_balances!
      @ingredient.ingredient_locations.where.not(quantity_on_hand: 0).includes(:location).each do |il|
        qty = il.quantity_on_hand.to_d
        StockAdjustment.create!(
          ingredient: @ingredient,
          user: @user,
          location: il.location,
          quantity_delta: -qty,
          adjustment_type: qty.positive? ? "manual_remove" : "manual_add",
          maintain_batches: true,
          reason_notes: I18n.t("inventory.ingredients.service.write_off_note")
        )
      end
    end
  end
end
