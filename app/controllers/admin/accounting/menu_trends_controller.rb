# frozen_string_literal: true

require "csv"

module Admin
  module Accounting
    # Menu item trends (see ::Accounting::MenuItemTrendsService): the last
    # complete week or month against the ones before it. No date range: the
    # periods are fixed so the comparison is always like for like. One row per
    # item, so no pagination, filtered by branch, category and bucket, and
    # exportable as CSV.
    class MenuTrendsController < BaseController
      before_action { require_feature!(:menu) }

      def index
        svc = ::Accounting::MenuItemTrendsService
        @period = svc::PERIODS.include?(params[:period]) ? params[:period] : "week"
        @locations = Location.branches.ordered
        @location = @locations.find_by(id: params[:location_id]) if params[:location_id].present?
        @categories = Category.order(:position, :name)
        @category = @categories.find_by(id: params[:category_id]) if params[:category_id].present?
        @bucket = params[:bucket] if svc::BUCKETS.include?(params[:bucket])

        @result = svc.new(period: @period, location_id: @location&.id, category_id: @category&.id).call(bucket: @bucket)

        respond_to do |format|
          format.html
          format.csv { send_data rows_csv, filename: "menu-trends-#{@period}-#{@result.current_range.first}.csv" }
        end
      end

      private

      def rows_csv
        scope = "accounting.menu_trends"
        num = ->(value) { value && format("%.1f", value) }
        CSV.generate(headers: true) do |csv|
          csv << %w[item category bucket units per_day baseline_per_day mix baseline_mix change so_far]
            .map { |k| t("#{scope}.columns.#{k}") }
          @result.rows.each do |r|
            csv << [r.name, r.category_name, r.bucket && t("#{scope}.buckets.#{r.bucket}.name"), r.units,
                    num.call(r.per_day), num.call(r.baseline_per_day), num.call(r.mix_pct),
                    num.call(r.baseline_mix_pct), num.call(r.change_pct), r.so_far_units]
          end
        end
      end
    end
  end
end
