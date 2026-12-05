# frozen_string_literal: true

module Admin
  module Accounting
    # One ingredient's theoretical use from sales (Inventory::IngredientUsageService):
    # which menu items and choices used it, per business day, per weekday × hour,
    # and against what actually left stock. Opened from a row of the Sales &
    # consumption report, or by picking an ingredient here.
    class IngredientUsageReportsController < BaseController
      before_action { require_feature!(:menu) }

      WEEKDAYS_SAT_FIRST = [6, 0, 1, 2, 3, 4, 5].freeze

      def index
        parse_date_range
        @locations = Location.branches.ordered
        @location = @locations.find_by(id: params[:location_id]) if params[:location_id].present?
        @ingredients = Ingredient.active.stocked.order(:name)
        @ingredient = @ingredients.find_by(id: params[:ingredient_id]) if params[:ingredient_id].present?
        prepare_hour_window
        return unless @ingredient

        @usage = ::Inventory::IngredientUsageService.new(
          @ingredient, @start_date, @end_date, location_id: @location&.id, hours: @window_hours
        ).call
        prepare_grid
        # Whole days only, like the stock-left card: movements carry their own time.
        unless @window_hours
          @reconciliation = ::Inventory::StockReconciliationService.new(
            @ingredient, @start_date, @end_date, theoretical_quantity: @usage[:total_quantity], location: @location
          ).call
        end
        prepare_quick_count
      end

      private

      # The "Count now" box: one branch picked, the user may take stock, and the
      # ingredient is counted there. Shows the balance right now, whatever dates
      # the page is on, since that is what the count is compared with.
      def prepare_quick_count
        return unless @location && current_user.can?("inventory:manage")
        return unless @ingredient.can_access_location?(@location)

        @quick_count = {
          on_hand: IngredientLocation.find_by(ingredient: @ingredient, location: @location)&.quantity_on_hand.to_d,
          # Read only: a GET must not open a manual branch's day.
          business_date: if BusinessDay.manual?(location: @location)
                           LocationOperatingDay.current_for(@location)&.business_date
                         else
                           BusinessDay.clock_today(location: @location)
                         end,
          busy_take: StockTake.active.find_by(location: @location),
          last: StockTakeItem.joins(:stock_take).includes(:stock_take)
            .where(ingredient_id: @ingredient.id, stock_takes: { location_id: @location.id, status: "completed" })
            .where.not(counted_quantity: nil)
            .order("stock_takes.completed_at DESC").first
        }
      end

      # A daily hour window (from_hour / to_hour, clock hours, "to" not
      # included), the same on every business day; it may cross midnight and is
      # read in the branch's business-day order. The whole day when not set.
      def prepare_hour_window
        start = BusinessDay.start_hour(location: @location).to_i
        @hour_options = (0..23).map { |i| (start + i) % 24 }
        from = Integer(params[:from_hour], exception: false)
        to = Integer(params[:to_hour], exception: false)
        from_pos = from && (0..23).cover?(from) ? (from - start) % 24 : 0
        to_pos = to && (0..23).cover?(to) ? ((to - start) % 24).then { |p| p.zero? ? 24 : p } : 24
        if from_pos < to_pos && [from_pos, to_pos] != [0, 24]
          @window_hours = @hour_options[from_pos...to_pos]
        end
        @from_hour = @hour_options[from_pos]
        @to_hour = @hour_options[to_pos % 24]
      end

      # Weekday × hour, Saturday first, each cell the average per day of that
      # weekday in the range. Columns: the window's hours, else first to last
      # busy hour.
      def prepare_grid
        cells = @usage[:by_weekday_hour]
        hours = if @window_hours
          @window_hours
        else
          busy = @hour_options.each_index.select { |i| cells.keys.any? { |(_, h)| h == @hour_options[i] } }
          busy.empty? ? [] : @hour_options[busy.first..busy.last]
        end
        days = (@start_date..@end_date).group_by(&:wday).transform_values(&:size)
        rows = WEEKDAYS_SAT_FIRST.map do |wday|
          n = days.fetch(wday, 0)
          values = hours.map { |h| { hour: h, total: cells.fetch([wday, h], 0), avg: n.positive? ? cells.fetch([wday, h], 0) / n : 0 } }
          { wday: wday, days: n, cells: values, avg: values.sum { |v| v[:avg] } }
        end
        @grid = { hours: cells.empty? ? [] : hours, rows: rows, max: rows.flat_map { |r| r[:cells].map { |c| c[:avg] } }.max.to_f }
      end
    end
  end
end
