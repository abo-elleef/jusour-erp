# frozen_string_literal: true

module Accounting
  # Units sold and revenue per business day (per month for long ranges) for a
  # set of order lines, every period in the range present so quiet days show
  # as zero. Drawn by admin/shared/_sales_chart (bars = units, line = revenue).
  # Used by the menu item Sales tab and the Sales & consumption report.
  #
  # lines must be joined to orders (business_date is read from there).
  # revenue_sql: the per-line revenue expression, so each page charts the same
  # revenue its own totals show.
  class SalesChartSeries
    # Up to this many days the chart has one point per business day; a longer
    # range is drawn per month so the bars stay readable.
    DAILY_LIMIT = 92

    Result = Struct.new(:monthly, :units, :revenue, keyword_init: true)

    def initialize(lines, from, to, revenue_sql: RevenueCalculator::ORDER_ITEM_LINE_REVENUE)
      @lines = lines
      @from, @to = [from, to].minmax
      @revenue_sql = revenue_sql
    end

    def call
      monthly = (@to - @from).to_i >= DAILY_LIMIT
      bucket = monthly ? "DATE_TRUNC('month', orders.business_date)::date" : "orders.business_date"
      rows = @lines.group(Arel.sql(bucket))
        .pluck(Arel.sql(bucket), Arel.sql("SUM(order_items.quantity)"), Arel.sql("SUM(#{@revenue_sql})"))
        .to_h { |period, units, cents| [period.to_date, [units.to_f, cents.to_i]] }
      periods = monthly ? (@from.beginning_of_month..@to).map(&:beginning_of_month).uniq : (@from..@to).to_a
      label = ->(d) { monthly ? I18n.l(d, format: "%b %Y") : d.iso8601 }
      Result.new(
        monthly: monthly,
        units: periods.to_h { |d| [label.(d), rows.dig(d, 0) || 0] },
        revenue: periods.to_h { |d| [label.(d), ((rows.dig(d, 1) || 0) / 100.0).round(2)] }
      )
    end
  end
end
