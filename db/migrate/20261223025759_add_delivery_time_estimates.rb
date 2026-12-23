# frozen_string_literal: true

# The expected time a public-menu customer sees: preparation (company, or the
# branch's own) plus the delivery area's minutes on the road. Blank = no time is
# shown. Each request keeps the time it was promised.
class AddDeliveryTimeEstimates < ActiveRecord::Migration[7.1]
  def change
    add_column :delivery_areas, :delivery_minutes, :integer

    %i[company_settings locations].each do |table|
      add_column table, :online_prep_min_minutes, :integer
      add_column table, :online_prep_max_minutes, :integer
    end

    add_column :online_order_requests, :eta_min_minutes, :integer
    add_column :online_order_requests, :eta_max_minutes, :integer
  end
end
