# frozen_string_literal: true

module Accounting
  # Which menu items are selling more or less than they usually do.
  #
  # The period judged is the last complete week (Saturday to Friday, per
  # config.beginning_of_week) or calendar month. It is compared with the
  # BASELINE_PERIODS before it. The running period is shown as "so far" and never
  # judged: a half week always looks like a decline.
  #
  # An item is judged on its share of all units sold (mix), not its count, so a
  # slow week for the whole restaurant does not flag every item. Units are also
  # shown per open day (a business date with at least one item sold), so a
  # closed day does not read as a drop.
  #
  # Orders are the Sales report's (completed, by business date), without staff
  # meals: those are not customer demand.
  #
  #   rising / declining  mix moved by CHANGE_PCT or more, either way
  #   stopped             sold steadily before, nothing in the judged period
  #   new                 nothing in the baseline, sold since
  #   no_sales            available on the menu, no sales in the judged period,
  #                       the baseline or so far
  #   low_volume          below MIN_UNITS_PER_DAY both before and now: too few
  #                       sales for a change to mean anything
  #   steady              everything else
  #
  # Until the baseline has BASELINE_PERIODS periods with sales the report is in
  # warm-up: items are ranked for the judged period and only no_sales is flagged.
  class MenuItemTrendsService
    PERIODS = %w[week month].freeze
    BASELINE_PERIODS = { "week" => 4, "month" => 3 }.freeze
    SERIES_PERIODS = 8
    MIN_UNITS_PER_DAY = 1.5
    CHANGE_PCT = 25
    BUCKETS = %w[rising declining stopped new no_sales low_volume steady].freeze

    Row = Struct.new(:key, :menu_item_id, :combo_id, :name, :category_name, :units, :baseline_units,
                     :so_far_units, :per_day, :baseline_per_day, :mix_pct, :baseline_mix_pct, :series,
                     :available, :bucket, keyword_init: true) do
      def change_pct
        return nil unless mix_pct && baseline_mix_pct&.positive?

        100.0 * (mix_pct - baseline_mix_pct) / baseline_mix_pct
      end
    end

    Result = Struct.new(:rows, :counts, :period, :current_range, :baseline_range, :running_range,
                        :series_starts, :baseline_periods_with_sales, :warm_up, keyword_init: true)

    def initialize(period: "week", as_of: Date.current, location_id: nil, category_id: nil)
      @period = PERIODS.include?(period) ? period : "week"
      @as_of = as_of.to_date
      @location_id = location_id
      @category_id = category_id
    end

    def call(bucket: nil)
      units = units_by_item_and_period
      days = open_days_by_period
      baseline_with_sales = baseline_starts.count { |start| days[start].to_i.positive? }
      warm_up = baseline_with_sales < BASELINE_PERIODS.fetch(@period) || days[current_start].to_i.zero?

      rows = build_rows(units, days)
      rows.each { |row| row.bucket = warm_up ? warm_up_bucket(row) : bucket_for(row) }
      counts = BUCKETS.index_with { |b| rows.count { |r| r.bucket == b } }
      shown = bucket ? rows.select { |r| r.bucket == bucket } : rows

      Result.new(
        rows: sort_rows(shown, warm_up), counts: counts, period: @period,
        current_range: current_start..(running_start - 1),
        baseline_range: baseline_starts.first..(current_start - 1),
        running_range: running_start..@as_of,
        series_starts: series_starts, baseline_periods_with_sales: baseline_with_sales, warm_up: warm_up
      )
    end

    private

    def step = @period == "week" ? 1.week : 1.month

    def running_start
      @running_start ||= @period == "week" ? @as_of.beginning_of_week : @as_of.beginning_of_month
    end

    def current_start = running_start - step

    def baseline_starts
      @baseline_starts ||= BASELINE_PERIODS.fetch(@period).downto(1).map { |n| current_start - (n * step) }
    end

    def series_starts
      @series_starts ||= (SERIES_PERIODS - 1).downto(0).map { |n| current_start - (n * step) }
    end

    def period_sql
      if @period == "week"
        start_wday = @as_of.beginning_of_week.wday
        "(orders.business_date - ((EXTRACT(DOW FROM orders.business_date)::int - #{start_wday} + 7) % 7))"
      else
        "date_trunc('month', orders.business_date)::date"
      end
    end

    def orders
      @orders ||= SalesReportService.orders_scope(series_starts.first, @as_of, location_id: @location_id)
                                    .where(staff_meal_user_id: nil)
    end

    # { [menu_item_id, combo_id] => { period_start => units } }
    def units_by_item_and_period
      lines = OrderItem.joins(:order).where(order_id: orders.select(:id))
      lines = lines.where(menu_item_id: MenuItem.where(category_id: @category_id).select(:id)) if @category_id
      lines.group(:menu_item_id, :combo_id, Arel.sql(period_sql))
           .pluck(:menu_item_id, :combo_id, Arel.sql(period_sql), Arel.sql("SUM(order_items.quantity)"))
           .each_with_object(Hash.new { |h, k| h[k] = Hash.new(0) }) do |(menu_item_id, combo_id, start, units), acc|
             acc[[menu_item_id, combo_id]][start.to_date] += units.to_i
           end
    end

    def open_days_by_period
      orders.joins(:order_items).group(Arel.sql(period_sql)).distinct.count(:business_date).transform_keys(&:to_date)
    end

    def build_rows(units, days)
      current_days = days[current_start].to_i
      baseline_days = baseline_starts.sum { |s| days[s].to_i }
      totals = { current: 0, baseline: 0 }
      units.each_value do |by_period|
        totals[:current] += by_period[current_start]
        totals[:baseline] += baseline_starts.sum { |s| by_period[s] }
      end

      keys = units.keys | no_sales_candidates.map { |id| [id, nil] }
      items = MenuItem.where(id: keys.filter_map(&:first)).includes(:category).index_by(&:id)
      combos = Combo.where(id: keys.filter_map(&:last)).index_by(&:id)
      combos_label = I18n.t("accounting.sales_reports.combos_category")

      keys.filter_map do |menu_item_id, combo_id|
        by_period = units[[menu_item_id, combo_id]]
        item = menu_item_id && items[menu_item_id]
        combo = combo_id && combos[combo_id]
        next if item.nil? && combo.nil?

        current = by_period[current_start]
        baseline = baseline_starts.sum { |s| by_period[s] }
        Row.new(
          key: [menu_item_id, combo_id], menu_item_id: menu_item_id, combo_id: combo_id,
          name: item ? item.name : combo.name, category_name: item ? item.category&.name : combos_label,
          units: current, baseline_units: baseline, so_far_units: by_period[running_start],
          per_day: current_days.positive? ? current.to_f / current_days : nil,
          baseline_per_day: baseline_days.positive? ? baseline.to_f / baseline_days : nil,
          mix_pct: totals[:current].positive? ? 100.0 * current / totals[:current] : nil,
          baseline_mix_pct: totals[:baseline].positive? ? 100.0 * baseline / totals[:baseline] : nil,
          series: series_starts.map { |s| days[s].to_i.positive? ? by_period[s].to_f / days[s] : nil },
          available: item&.available?
        )
      end.reject { |row| row.units.zero? && row.baseline_units.zero? && row.so_far_units.zero? && !row.available }
    end

    def no_sales_candidates
      scope = MenuItem.where(available: true)
      scope = scope.where(category_id: @category_id) if @category_id
      scope.pluck(:id)
    end

    def bucket_for(row)
      return "no_sales" if row.units.zero? && row.baseline_units.zero? && row.so_far_units.zero?
      return "new" if row.baseline_units.zero?

      return "low_volume" if [row.baseline_per_day.to_f, row.per_day.to_f].max < MIN_UNITS_PER_DAY
      return "stopped" if row.units.zero?

      change = row.change_pct
      if change >= CHANGE_PCT then "rising"
      elsif change <= -CHANGE_PCT then "declining"
      else "steady"
      end
    end

    def warm_up_bucket(row)
      "no_sales" if row.units.zero? && row.baseline_units.zero? && row.so_far_units.zero?
    end

    def sort_rows(rows, warm_up)
      if warm_up
        rows.sort_by { |r| [-r.units, -r.baseline_units, -r.so_far_units, r.name.to_s.downcase] }
      else
        rows.sort_by { |r| [BUCKETS.index(r.bucket), -r.change_pct.to_f.abs, -r.units, r.name.to_s.downcase] }
      end
    end
  end
end
