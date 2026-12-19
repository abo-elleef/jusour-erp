# frozen_string_literal: true

module Accounting
  # Expense and income broken down by category over a date range: what each
  # category cost or earned, how much of the total it accounts for, and how it
  # moved over time. Vouchers paid straight to a category count with the records.
  #
  class CategoryAnalysisService
    GRANULARITIES = %w[day week month].freeze
    KINDS = %w[both expense income].freeze

    Row = Struct.new(:category, :kind, :total_cents, :entry_count, :amounts,
                     :share_pct, :previous_cents, keyword_init: true) do
      def average_cents
        entry_count.zero? ? 0 : (total_cents.to_f / entry_count).round
      end

      def change_cents = total_cents - previous_cents.to_i

      # nil when there was nothing before: a new category has no % change.
      def change_pct = previous_cents.to_i.zero? ? nil : change_cents * 100.0 / previous_cents
    end

    Result = Struct.new(:rows, :periods, :period_labels, :period_bounds, :granularity,
                        :series, :expense_cents, :income_cents, :entry_count,
                        :categories, :previous_start, :previous_end, keyword_init: true) do
      def net_cents
        income_cents - expense_cents
      end

      # The expense categories that grew most against the previous period.
      def biggest_increases(limit = 3)
        rows.select { |row| row.kind == :expense && row.change_cents.positive? }.max_by(limit, &:change_cents)
      end
    end

    # location_id: one branch, or JournalEntry::COMPANY_WIDE for records with no
    # branch; blank for all.
    def initialize(start_date:, end_date:, kind: nil, category_ids: nil, granularity: nil, location_id: nil)
      @location_id = location_id.presence
      @start_date = start_date
      @end_date = end_date
      @kind = KINDS.include?(kind.to_s) ? kind.to_s : "both"
      @category_ids = Array(category_ids).compact_blank.presence
      @granularity = GRANULARITIES.include?(granularity.to_s) ? granularity.to_s : default_granularity
    end

    def call
      rows = []
      rows.concat(build_rows(:expense)) if @kind != "income"
      rows.concat(build_rows(:income)) if @kind != "expense"

      expense_cents = rows.select { |row| row.kind == :expense }.sum(&:total_cents)
      income_cents = rows.select { |row| row.kind == :income }.sum(&:total_cents)
      # Share is of the side a category belongs to: a rent line is 30% of spend,
      # not 30% of "everything that moved", which would mean nothing.
      assign_shares!(rows, expense_cents, income_cents)

      Result.new(
        rows: rows.sort_by { |row| [row.kind == :expense ? 0 : 1, -row.total_cents] },
        periods: periods,
        period_labels: periods.map { |period| period_label(period) },
        period_bounds: periods.index_with { |period| period_bounds(period) },
        granularity: @granularity,
        series: build_series(rows),
        expense_cents: expense_cents,
        income_cents: income_cents,
        entry_count: rows.sum(&:entry_count),
        categories: available_categories,
        previous_start: previous_range.first,
        previous_end: previous_range.last
      )
    end

    private

    def build_rows(kind)
      date_column = kind == :expense ? :expense_date : :income_date
      category_key = kind == :expense ? :expense_category_id : :income_category_id

      scope = (kind == :expense ? ExpenseMovement : IncomeMovement)
        .where(date_column => @start_date..@end_date)
      scope = scope.where(category_key => @category_ids) if @category_ids
      scope = scope.for_location(@location_id) if @location_id

      # Aggregated in the database: a year of entries is far too many to load.
      totals = scope.group(category_key, date_column).pluck(
        category_key, date_column, Arel.sql("SUM(amount_cents)"), Arel.sql("COUNT(*)")
      )
      return [] if totals.empty?

      categories = (kind == :expense ? ExpenseCategory : IncomeCategory)
        .where(id: totals.map(&:first).uniq).index_by(&:id)

      grouped = Hash.new { |hash, key| hash[key] = { amounts: Hash.new(0), count: 0 } }
      totals.each do |category_id, date, sum_cents, count|
        bucket = grouped[category_id]
        bucket[:amounts][period_for(date)] += sum_cents.to_i
        bucket[:count] += count.to_i
      end

      grouped.filter_map do |category_id, bucket|
        category = categories[category_id]
        next if category.nil?

        Row.new(
          category: category,
          kind: kind,
          total_cents: bucket[:amounts].values.sum,
          entry_count: bucket[:count],
          amounts: bucket[:amounts],
          share_pct: 0,
          previous_cents: previous_totals(kind).fetch(category_id, 0)
        )
      end
    end

    # The same categories over the period just before, for the change columns.
    def previous_totals(kind)
      @previous_totals ||= {}
      @previous_totals[kind] ||= begin
        model = kind == :expense ? ExpenseMovement : IncomeMovement
        date_column = kind == :expense ? :expense_date : :income_date
        category_key = kind == :expense ? :expense_category_id : :income_category_id
        scope = model.where(date_column => previous_range)
        scope = scope.where(category_key => @category_ids) if @category_ids
        scope = scope.for_location(@location_id) if @location_id
        scope.group(category_key).sum(:amount_cents).transform_values(&:to_i)
      end
    end

    # Whole calendar months compare with the same number of months before
    # (October with September, a quarter with the quarter before); any other
    # range with the same number of days just before it.
    def previous_range
      @previous_range ||= begin
        if @start_date == @start_date.beginning_of_month && @end_date == @end_date.end_of_month
          months = (@end_date.year * 12 + @end_date.month) - (@start_date.year * 12 + @start_date.month) + 1
          (@start_date << months)..(@start_date - 1)
        else
          finish = @start_date - 1
          (finish - (@end_date - @start_date))..finish
        end
      end
    end

    def assign_shares!(rows, expense_cents, income_cents)
      rows.each do |row|
        side_total = row.kind == :expense ? expense_cents : income_cents
        row.share_pct = side_total.zero? ? 0.0 : ((row.total_cents * 100.0) / side_total).round(1)
      end
    end

    # Chart values are in currency units, not cents — the axis is read as money.
    def build_series(rows)
      rows
        .sort_by { |row| -row.total_cents }
        .map do |row|
          {
            row: row,
            key: "#{row.kind}-#{row.category.id}",
            total_cents: row.total_cents,
            data: periods.index_with { |period| (row.amounts[period] || 0) / 100.0 }
          }
        end
    end

    # Every category that could be filtered on, whether or not it has entries in
    # the current range — otherwise the filter can only ever narrow.
    def available_categories
      {
        expense: @kind == "income" ? [] : ExpenseCategory.ordered.to_a,
        income: @kind == "expense" ? [] : IncomeCategory.ordered.to_a
      }
    end

    def periods
      @periods ||= begin
        list = []
        cursor = period_for(@start_date)
        last = period_for(@end_date)
        while cursor <= last
          list << cursor
          cursor = advance(cursor)
        end
        list
      end
    end

    # The window a bucket actually covers, clamped to the report's own range.
    # Without the clamp a drill-down on the first or last bucket would list
    # entries from outside the analysed range, and the total on screen would not
    # match the rows it opened.
    def period_bounds(period)
      finish = case @granularity
               when "week" then period.end_of_week
               when "month" then period.end_of_month
               else period
               end

      [[period, @start_date].max, [finish, @end_date].min]
    end

    def period_for(date)
      case @granularity
      when "week" then date.beginning_of_week
      when "month" then date.beginning_of_month
      else date
      end
    end

    def advance(period)
      case @granularity
      when "week" then period + 1.week
      when "month" then period + 1.month
      else period + 1.day
      end
    end

    def period_label(period)
      case @granularity
      when "month" then I18n.l(period, format: "%B %Y")
      when "week" then week_label(period)
      else I18n.l(period, format: "%a %d %b")
      end
    end

    # Weeks run Saturday to Friday, set app-wide by config.beginning_of_week so
    # payroll, the overtime check and every weekly report agree. The label spells
    # out both ends: a lone start date leaves the reader guessing where it stops.
    def week_label(period)
      finish = period.end_of_week
      start_format = period.month == finish.month ? "%d" : "%d %b"
      "#{I18n.l(period, format: start_format)} – #{I18n.l(finish, format: "%d %b")}"
    end

    # A day-by-day line over a year is unreadable; pick a bucket that fits the
    # range unless the accountant asked for a specific one.
    def default_granularity
      days = (@end_date - @start_date).to_i
      return "day" if days <= 45
      return "week" if days <= 400

      "month"
    end
  end
end
