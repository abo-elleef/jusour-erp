# frozen_string_literal: true

require "csv"

module Admin
  module Accounting
    # How long orders spend in each stage (::Accounting::StageTimeReportService):
    # one row per business day, per branch or per order. Only the order view is
    # paginated; days and branches are short lists.
    class StageTimeReportsController < BaseController
      before_action { require_feature!(:menu) }

      TABS = %w[day branch order].freeze

      def index
        parse_date_range(default_start: Date.current.beginning_of_week(:saturday))
        @tab = TABS.include?(params[:tab]) ? params[:tab] : "day"
        @locations = Location.branches.ordered
        @location = @locations.find_by(id: params[:location_id]) if params[:location_id].present?
        @order_type = params[:order_type] if Order::ORDER_TYPES.include?(params[:order_type])
        @stages = ::Accounting::StageTimeReportService::STAGES.keys
        # The delivery columns say nothing about pickup or table orders.
        @stages -= %w[handover road to_delivered] if @order_type && @order_type != "delivery"
        @service = ::Accounting::StageTimeReportService.new(@start_date, @end_date, location_id: @location&.id,
                                                                                  order_type: @order_type)
        @tab == "order" ? load_orders : load_groups

        respond_to do |format|
          format.html { @pagy, @orders = pagy(:offset, @orders, limit: 50, count: @service.orders.count) if @orders }
          format.csv { send_data csv, filename: "stage-times-#{@tab}-#{@start_date}-#{@end_date}.csv" }
        end
      end

      private

      def load_orders
        set_sort(%w[placed] + @stages, "placed", "desc")
        @orders = @service.order_rows(sort: @sort, direction: @direction)
      end

      def load_groups
        set_sort(%w[key orders] + @stages, "key", "asc")
        # Every location, not only today's branches: an old order may sit on one
        # that is closed now.
        @location_by_id = Location.all.index_by(&:id) if @tab == "branch"
        key_name = @tab == "branch" ? ->(id) { @location_by_id[id]&.name.to_s.downcase } : :itself.to_proc
        @rows = @service.rows(group: @tab, sort: @sort, direction: @direction, key_name: key_name)
        @totals = @service.totals
      end

      def set_sort(allowed, default, default_direction)
        known = allowed.include?(params[:sort])
        @sort = known ? params[:sort] : default
        @direction = known && %w[asc desc].include?(params[:dir]) ? params[:dir] : default_direction
      end

      def csv
        CSV.generate { |csv| @tab == "order" ? orders_csv(csv) : groups_csv(csv) }
      end

      def groups_csv(csv)
        scope = "accounting.stage_time_reports"
        csv << [@tab == "branch" ? t("accounting.sales_reports.branch") : t("#{scope}.day"), t("#{scope}.orders")] +
               @stages.flat_map { |s| %w[average median count].map { |f| t("#{scope}.csv_#{f}", stage: t("#{scope}.stages.#{s}")) } }
        @rows.each do |row|
          csv << [@tab == "branch" ? @location_by_id[row.key]&.name : row.key, row.orders] +
                 @stages.flat_map { |s| f = row.figures[s]; [minutes(f.average), minutes(f.median), f.count] }
        end
      end

      def orders_csv(csv)
        scope = "accounting.stage_time_reports"
        csv << [t("#{scope}.day"), t("#{scope}.order"), t("accounting.sales_reports.branch"), t("#{scope}.type"), t("#{scope}.status")] +
               @stages.map { |s| t("#{scope}.csv_minutes", stage: t("#{scope}.stages.#{s}")) }
        @orders.each do |order|
          csv << [order.business_date, order.order_number, order.location&.name, order.order_type_label,
                  helpers.order_status_label(order.status)] + @stages.map { |s| minutes(order["#{s}_seconds"]) }
        end
      end

      def minutes(seconds)
        seconds && (seconds / 60.0).round(1)
      end
    end
  end
end
