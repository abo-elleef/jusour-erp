# frozen_string_literal: true

class AddDefaultSalesLocationToLocations < ActiveRecord::Migration[7.1]
  def change
    add_column :locations, :default_sales_location, :boolean, default: false, null: false
  end
end
