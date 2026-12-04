# frozen_string_literal: true

require "csv"

module Admin
  module Accounting
    # Food cost per menu item against each branch's target, with what to do
    # about the items above it (see ::Accounting::FoodCostReviewService). One
    # row per item sold in the range, so no pagination: a menu has tens of
    # items. Sortable by every number, filtered by date range, branch,
    # category and status, and exportable as CSV. Split into tabs (All items,
    # Needs review, Ingredient costs) so a long review list never buries the table.
    class FoodCostsController < BaseController
      TABS = %w[items review costs].freeze

      before_action { require_feature!(:menu) }

      def index
        parse_date_range(default_start: 29.days.ago.to_date)
        @locations = Location.branches.ordered
        @location = @locations.find_by(id: params[:location_id]) if params[:location_id].present?
        @categories = Category.order(:position, :name)
        @category = @categories.find_by(id: params[:category_id]) if params[:category_id].present?
        svc = ::Accounting::FoodCostReviewService
        @status = params[:status] if svc::STATUSES.include?(params[:status])
        @sort = svc::SORTS.include?(params[:sort]) ? params[:sort] : "over"
        @direction = params[:dir] == "asc" ? "asc" : "desc"

        @result = svc.new(@start_date, @end_date, location_id: @location&.id, category_id: @category&.id)
          .call(sort: @sort, direction: @direction, status: @status)
        # Ingredient costs is a tab only when some cost needs updating.
        @tabs = TABS.reject { |tab| tab == "costs" && @result.cost_checks.empty? }
        @tab = @tabs.include?(params[:tab]) ? params[:tab] : @tabs.first

        respond_to do |format|
          format.html
          format.csv { send_data rows_csv, filename: "food-cost-#{@start_date}-#{@end_date}.csv" }
        end
      end

      private

      def rows_csv
        money = ->(cents) { cents.nil? ? "" : format("%.2f", cents / 100.0) }
        CSV.generate do |csv|
          csv << %w[item category status units sales cost food_cost_pct target_pct gap_pts above_target
                    avg_price target_price recommendations]
          @result.rows.each do |r|
            csv << [r.menu_item.name, r.menu_item.category&.name, r.status, r.units, money.call(r.sales_cents),
                    money.call(r.cost_cents), r.food_cost_pct, r.target_pct, r.gap_pts, money.call([r.over_cents, 0].max),
                    money.call(r.avg_price_cents), money.call(r.target_price_cents), r.recommendations.map(&:kind).join(" ")]
          end
        end
      end
    end
  end
end
