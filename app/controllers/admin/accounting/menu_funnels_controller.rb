# frozen_string_literal: true

require "csv"

module Admin
  module Accounting
    # Public-menu visits and how far they got, up to accepted online orders (see
    # ::Accounting::MenuFunnelReportService). The funnel for the whole selection,
    # then one row per day, source or branch, so no pages. Sortable by every
    # column; filtered by business-day range, branch and source; exportable as CSV.
    class MenuFunnelsController < BaseController
      # Tabs beside the groups (::Accounting::MenuCheckoutStopsService).
      CHECKOUT_TABS = %w[stops refusals].freeze

      before_action { require_feature!(:menu) }

      def index
        parse_date_range(default_start: Date.current.beginning_of_week(:saturday))
        service_class = ::Accounting::MenuFunnelReportService
        @locations = Location.branches.ordered
        @location = @locations.find_by(id: params[:location_id]) if params[:location_id].present?
        @source = params[:source] if MenuVisit::SOURCES.include?(params[:source])
        @group = params[:group] if service_class::GROUPS.key?(params[:group])
        @tab = params[:group] if CHECKOUT_TABS.include?(params[:group])
        @group ||= "day"
        @sort = service_class::SORTS.include?(params[:sort]) ? params[:sort] : (@group == "day" ? "name" : "menu")
        @direction = params[:dir] == "asc" ? "asc" : "desc"
        @rows, @totals = service_class.new(@start_date, @end_date, location_id: @location&.id, source: @source)
                                      .rows(group: @group, sort: @sort, direction: @direction)

        if @tab
          @checkout_rows = ::Accounting::MenuCheckoutStopsService.new(@start_date, @end_date, location_id: @location&.id, source: @source)
                                                                 .public_send(@tab)
        end

        respond_to do |format|
          format.html
          format.csv { send_data @tab ? checkout_csv : rows_csv, filename: "menu-visits-#{@tab || @group}-#{@start_date}-#{@end_date}.csv" }
        end
      end

      private

      def checkout_csv
        scope = "accounting.menu_funnels"
        columns = @tab == "stops" ? %i[visits pickup delivery] : %i[visits sent times]
        CSV.generate(headers: true) do |csv|
          csv << [t("#{scope}.#{@tab}.name"), *columns.map { |column| t("#{scope}.#{@tab}.#{column}") }]
          @checkout_rows.each { |row| csv << [helpers.menu_checkout_reason(row), *columns.map { |column| row[column] }] }
        end
      end

      def rows_csv
        scope = "accounting.menu_funnels"
        steps = ::Accounting::MenuFunnelReportService::STEPS
        CSV.generate(headers: true) do |csv|
          csv << [t("#{scope}.#{@group}"), t("#{scope}.visitors"), *steps.map { |step| t("#{scope}.steps.#{step}") },
                  t("#{scope}.new"), t("#{scope}.repeat"), t("#{scope}.closed")]
          @rows.each do |row|
            csv << [row.name, row.visitors, *row.counts, row.new_count("menu"), row.repeat_count("menu"), row.closed]
          end
        end
      end
    end
  end
end
