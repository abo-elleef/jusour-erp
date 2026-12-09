# frozen_string_literal: true

require "csv"

module Admin
  module Accounting
    # Combined management report: what was sold (menu items) and what it consumed
    # in ingredients (theoretical vs actual), over a date range. Split into
    # tabs (Menu items sold, Ingredients consumed) like the food cost report,
    # so one long table never buries the other.
    class UsageReportsController < BaseController
      TABS = %w[items consumption].freeze

      before_action { require_feature!(:menu) }

      def index
        parse_date_range
        # Optional menu category: both tabs then count only that category's
        # sales. Consumption shows theoretical only (see the service).
        @categories = Category.order(:position, :name)
        @category = @categories.find_by(id: params[:category_id]) if params[:category_id].present?
        food_cost = ::Accounting::FoodCostService.new(@start_date, @end_date, category_id: @category&.id)
        @food_cost = food_cost.call
        # Units and net revenue per day (per month for long ranges): the same
        # lines and revenue as the items table, so the chart adds up to its total.
        @sales_chart = ::Accounting::SalesChartSeries.new(food_cost.lines, @start_date, @end_date,
          revenue_sql: ::Accounting::FoodCostService::NET_LINE_REVENUE).call

        consumption = ::Inventory::IngredientConsumptionService.new(@start_date, @end_date, category_id: @category&.id).call
        @completed_orders_count = consumption[:completed_orders_count]
        @total_theoretical = consumption[:total_theoretical]
        @total_actual = consumption[:total_actual]
        @consumption_rows = consumption[:rows]
          .select { |row| row[:theoretical].positive? || row[:actual]&.positive? }
          .sort_by { |row| -row[:theoretical] }
        @tabs = TABS
        @tab = TABS.include?(params[:tab]) ? params[:tab] : TABS.first

        respond_to do |format|
          format.html
          format.csv do
            send_data usage_csv,
              filename: ["sales-consumption", @category&.name&.parameterize.presence, @start_date, @end_date].compact.join("-") + ".csv",
              type: "text/csv; charset=utf-8"
          end
        end
      end

      private

      def usage_csv
        money = ->(cents) { helpers.format_money(cents) }
        body = CSV.generate do |csv|
          csv << ["Menu items sold", "#{@start_date} to #{@end_date}", @category&.name].compact
          csv << ["Item", "Units sold", "Revenue", "Ingredient cost", "Food cost %"]
          @food_cost[:items].each do |row|
            csv << [
              row[:item].name,
              row[:units_sold],
              money.call(row[:revenue_cents]),
              money.call(row[:cost_cents]),
              "#{row[:food_cost_pct]}%"
            ]
          end
          csv << ["Total", "", money.call(@food_cost[:total_revenue_cents]),
                  money.call(@food_cost[:total_cost_cents]), "#{@food_cost[:overall_food_cost_pct]}%"]

          csv << []
          csv << ["Ingredients consumed", "theoretical (from sales) vs actual (from stock)"]
          if @category
            csv << ["Ingredient", "Unit", "Theoretical"]
            @consumption_rows.each { |row| csv << [row[:ingredient].name, row[:ingredient].unit, row[:theoretical]] }
          else
            csv << ["Ingredient", "Unit", "Theoretical", "Actual", "Variance", "Variance %"]
            @consumption_rows.each do |row|
              csv << [
                row[:ingredient].name,
                row[:ingredient].unit,
                row[:theoretical],
                row[:actual],
                row[:variance],
                "#{row[:variance_pct]}%"
              ]
            end
          end
        end
        "﻿#{body}"
      end
    end
  end
end
