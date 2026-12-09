# frozen_string_literal: true

require "csv"

module Admin
  module Accounting
    # POS upsell results (see ::Accounting::UpsellReportService): per suggestion
    # or per cashier, how often the popup suggested it, how often it was added,
    # and the sales it added. One row per suggestion or cashier, so no pages.
    # Sortable by every column; filtered by business-day range, branch and the
    # Sales report's include-open switch; exportable as CSV.
    class UpsellReportsController < BaseController
      before_action { require_feature!(:menu) }

      def index
        parse_date_range(default_start: Date.current.beginning_of_week(:saturday))
        @include_open = params[:include_open] == "1"
        @locations = Location.branches.ordered
        @location = @locations.find_by(id: params[:location_id]) if params[:location_id].present?
        @group = ::Accounting::UpsellReportService::GROUPS.include?(params[:group]) ? params[:group] : "suggestion"
        @sort = ::Accounting::UpsellReportService::SORTS.include?(params[:sort]) ? params[:sort] : "sales"
        @direction = params[:dir] == "asc" ? "asc" : "desc"
        @channel = params[:channel] if ::Accounting::UpsellReportService::CHANNELS.key?(params[:channel])

        service = ::Accounting::UpsellReportService.new(@start_date, @end_date, location_id: @location&.id,
                                                                              include_open: @include_open, channel: @channel)
        @rows, @totals = service.rows(group: @group, sort: @sort, direction: @direction)
        @total_orders = service.total_orders

        respond_to do |format|
          format.html
          format.csv { send_data rows_csv, filename: "upsell-#{@group}-#{@start_date}-#{@end_date}.csv" }
        end
      end

      private

      def rows_csv
        scope = "accounting.upsell_reports"
        CSV.generate(headers: true) do |csv|
          csv << [t("#{scope}.#{@group}"), t("#{scope}.shown"), t("#{scope}.added"), t("#{scope}.rate"), t("#{scope}.sales")]
          @rows.each do |r|
            csv << [r.customer? ? t("accounting.upsell_reports.customer") : r.name, r.shown, r.added, r.rate.round(1), format("%.2f", r.sales_cents / 100.0)]
          end
        end
      end
    end
  end
end
