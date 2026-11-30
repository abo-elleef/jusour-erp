# frozen_string_literal: true

# The business day a count's corrections belong to. Set when the take is
# applied; older takes stay blank and keep reading on the calendar day.
class AddBusinessDateToStockTakes < ActiveRecord::Migration[7.1]
  def change
    add_column :stock_takes, :business_date, :date
  end
end
