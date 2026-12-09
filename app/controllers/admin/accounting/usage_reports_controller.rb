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
      # By day table: sortable columns, newest day first by default.
      DAY_SORTS = %w[date units revenue cost pct].freeze
      DAY_SORT_KEYS = { "date" => :business_date, "units" => :units_sold, "revenue" => :revenue_cents,
                        "cost" => :cost_cents, "pct" => :food_cost_pct }.freeze

      before_action { require_feature!(:menu) }

      def index
        parse_date_range
        # Optional menu category: both tabs then count only that category's
        # sales. Consumption shows theoretical only (see the service).
        @categories = Category.order(:position, :name)
        @category = @categories.find_by(id: params[:category_id]) if params[:category_id].present?
        food_cost = ::Accounting::FoodCostService.new(@start_date, @end_date, category_id: @category&.id)
        @food_cost = food_cost.call
        @food_cost_service = food_cost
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
        # Items tab: per item (each opening its choices), or one row per business day.
        @by_day = params[:group] == "day"
        if @tab == "items" && request.format.html?
          if @by_day
            @day_sort = DAY_SORTS.include?(params[:sort]) ? params[:sort] : "date"
            @day_dir = params[:dir] == "asc" ? "asc" : "desc"
            @days = food_cost.by_day.sort_by { |d| d[DAY_SORT_KEYS[@day_sort]] }
            @days.reverse! if @day_dir == "desc"
          else
            @choices = food_cost.choices(@food_cost[:items])
          end
        end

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
          choices = @food_cost_service.choices(@food_cost[:items])
          @food_cost[:items].each do |row|
            csv << [
              row[:item].name,
              row[:units_sold],
              money.call(row[:revenue_cents]),
              money.call(row[:cost_cents]),
              "#{row[:food_cost_pct]}%"
            ]
            # Its choices under it, "group: choice", indented.
            Array(choices[row[:item].id]).each do |group|
              group[:choices].each do |c|
                csv << ["    #{group[:name]}: #{c[:name]}", c[:units_sold], money.call(c[:revenue_cents]),
                        money.call(c[:cost_cents]), "#{c[:food_cost_pct]}%"]
              end
            end
          end
          csv << ["Total", @food_cost[:items].sum { |i| i[:units_sold] }, money.call(@food_cost[:total_revenue_cents]),
                  money.call(@food_cost[:total_cost_cents]), "#{@food_cost[:overall_food_cost_pct]}%"]

          csv << []
          csv << ["By business day"]
          csv << ["Business day", "Orders", "Units sold", "Revenue", "Ingredient cost", "Food cost %"]
          @food_cost_service.by_day.reverse_each do |d|
            csv << [d[:business_date].iso8601, d[:orders_count], d[:units_sold], money.call(d[:revenue_cents]),
                    money.call(d[:cost_cents]), "#{d[:food_cost_pct]}%"]
          end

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
