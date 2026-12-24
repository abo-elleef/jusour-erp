# frozen_string_literal: true

module Inventory
  # One notification a day per owner, manager and accountant: how many items are at or below
  # their reorder level, linking to the Low stock page. It stands in for the
  # per-sale alerts that used to repeat while an item stayed low; the alert now
  # fires only on the drop below the level (Inventory::LowStockAlert).
  #
  # Counts what the Low stock page lists, so the number matches what the link
  # opens. Companies with nothing low get nothing.
  #
  # Run by `bin/rails inventory:low_stock_digest` from Heroku Scheduler.
  class LowStockDigestJob < ApplicationJob
    queue_as :default

    def perform
      Company.find_each do |company|
        with_company(company) { deliver_for_current_company }
      end
    end

    private

    def deliver_for_current_company
      low = Ingredient.active.stocked.low_stock
      count = low.count
      return if count.zero?

      Inventory::NotifyService.deliver_to_managers(
        message_key: "low_stock_digest",
        message_params: { count: count, out_of_stock: low.out_of_stock.count },
        path: Rails.application.routes.url_helpers.low_stock_admin_inventory_ingredients_path
      )
    end
  end
end
