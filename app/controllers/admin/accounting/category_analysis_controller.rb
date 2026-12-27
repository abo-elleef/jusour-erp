# frozen_string_literal: true

require "csv"

module Admin
  module Accounting
    # Expense and income by category over a date range — what each category cost
    # or earned, its share of that side, and how it moved over time.
    class CategoryAnalysisController < BaseController
      def index
        parse_date_range(default_start: 30.days.ago.to_date)

        @kind = params[:kind].presence_in(::Accounting::CategoryAnalysisService::KINDS) || "both"
        @category_ids = Array(params[:category_ids]).compact_blank
        @granularity = params[:granularity]
        @location_id = params[:location_id].presence

        @analysis = ::Accounting::CategoryAnalysisService.new(
          start_date: @start_date,
          end_date: @end_date,
          kind: @kind,
          category_ids: @category_ids,
          granularity: @granularity,
          location_id: @location_id
        ).call

        respond_to do |format|
          format.html
          format.csv do
            send_data "\ufeff#{analysis_csv}",
              filename: "category-analysis-#{@start_date}-#{@end_date}.csv",
              type: "text/csv; charset=utf-8"
          end
        end
      end

      private

      # Plain decimals, not formatted money: the file is opened in a spreadsheet
      # to be added up.
      def csv_amount(cents)
        format("%.2f", cents.to_d / 100)
      end

      # Sent after a UTF-8 mark, so Excel reads the Arabic names.
      def analysis_csv
        CSV.generate do |csv|
          csv << ["Category analysis", "#{@start_date} to #{@end_date}"]
          csv << ["Type", "Category", "Entries", "Total", "Previous period", "Change", "Change %", "Share %", "Average"] + @analysis.period_labels
          @analysis.rows.each do |row|
            csv << [
              row.kind.to_s,
              row.category.name,
              row.entry_count,
              csv_amount(row.total_cents),
              csv_amount(row.previous_cents),
              csv_amount(row.change_cents),
              row.change_pct&.round(1),
              row.share_pct,
              csv_amount(row.average_cents)
            ] + @analysis.periods.map { |period| csv_amount(row.amounts[period] || 0) }
          end
          csv << []
          csv << ["Total expense", csv_amount(@analysis.expense_cents)]
          csv << ["Total income", csv_amount(@analysis.income_cents)]
          csv << ["Net", csv_amount(@analysis.net_cents)]
        end
      end
    end
  end
end
