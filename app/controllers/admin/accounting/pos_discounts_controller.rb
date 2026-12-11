# frozen_string_literal: true

require "csv"

module Admin
  module Accounting
    # Cashier discounts (::Accounting::PosDiscountsReportService): the daily look at
    # who gave which discount, on which order and why — per order (paged) or per
    # cashier. Filtered by business-day range, branch, cashier, above-limit only
    # and the Sales report's include-open switch; sortable; exportable as CSV.
    class PosDiscountsController < BaseController
      before_action { require_feature!(:menu) }

      PER_PAGE = 50

      def index
        parse_date_range(default_start: Date.current)
        @include_open = params[:include_open] == "1"
        @above_limit = params[:above_limit] == "1"
        @locations = Location.branches.ordered
        @location = @locations.find_by(id: params[:location_id]) if params[:location_id].present?
        @group = ::Accounting::PosDiscountsReportService::GROUPS.include?(params[:group]) ? params[:group] : "orders"
        sorts = @group == "orders" ? ::Accounting::PosDiscountsReportService::ORDER_SORTS : ::Accounting::PosDiscountsReportService::CASHIER_SORTS
        @sort = sorts.include?(params[:sort]) ? params[:sort] : (@group == "orders" ? "date" : "amount")
        @direction = params[:dir] == "asc" ? "asc" : "desc"

        filters = { location_id: @location&.id, include_open: @include_open }
        @cashier_options = ::Accounting::PosDiscountsReportService.new(@start_date, @end_date, **filters).cashier_options
        @cashier_id = params[:cashier_id] if @cashier_options.any? { |_, id| id == params[:cashier_id] }

        service = ::Accounting::PosDiscountsReportService.new(@start_date, @end_date, **filters,
                                                              cashier_id: @cashier_id, above_limit: @above_limit)
        @totals = service.totals

        respond_to do |format|
          format.html do
            if @group == "orders"
              @pagy, @discounts = pagy(:offset, service.discounts(sort: @sort, direction: @direction), limit: PER_PAGE)
            else
              @rows = service.cashier_rows(sort: @sort, direction: @direction)
            end
          end
          format.csv do
            send_data discounts_csv(service.discounts(sort: @sort, direction: @direction)),
                      filename: "pos-discounts-#{@start_date}-#{@end_date}.csv"
          end
        end
      end

      private

      def discounts_csv(discounts)
        scope = "accounting.pos_discounts"
        CSV.generate(headers: true) do |csv|
          csv << [t("#{scope}.business_date"), t("#{scope}.time"), t("#{scope}.order"), t("accounting.sales_reports.branch"),
                  t("#{scope}.cashier"), t("#{scope}.type"), t("#{scope}.typed"), t("#{scope}.percent"),
                  t("#{scope}.amount"), t("#{scope}.above_limit"), t("#{scope}.reason")]
          discounts.each do |d|
            order = d.order
            csv << [order.business_date, order.ticket_time&.strftime("%H:%M"), order.display_reference, order.location&.name,
                    d.applied_by&.name, t("pos.discount.types.#{d.discount_type}"),
                    d.percentage? ? "#{format('%g', d.percent)}%" : helpers.format_amount(d.requested_amount_cents.to_i),
                    d.effective_percent.to_f.round(1), helpers.format_amount(d.amount_cents),
                    d.pin_approved? ? t("#{scope}.above_limit") : "", d.reason]
          end
        end
      end
    end
  end
end
