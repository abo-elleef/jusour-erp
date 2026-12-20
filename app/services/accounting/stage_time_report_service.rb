# frozen_string_literal: true

module Accounting
  # How long orders spend in each stage (see OrderStages), by business day, by
  # branch and order by order.
  #
  # Counts placed and completed orders; never drafts or voided ones. Orders from
  # the offline register are left out: they reach the kitchen screen only when
  # they sync, so their times measure the outage.
  #
  # A stage is measured only on orders where both its ends were marked, so every
  # figure carries its own number of orders.
  class StageTimeReportService
    # stage => [from, to]
    STAGES = {
      "wait"         => %w[placed_at prep_started_at],
      "prep"         => %w[prep_started_at ready_at],
      "to_ready"     => %w[placed_at ready_at],
      "handover"     => %w[ready_at picked_up_at],
      "road"         => %w[picked_up_at delivered_at],
      "to_delivered" => %w[placed_at delivered_at]
    }.freeze
    GROUPS = { "day" => "orders.business_date", "branch" => "orders.location_id" }.freeze

    # Seconds, or NULL when an end is missing or the two were pressed in the
    # wrong order (the kitchen marks Ready after the driver already left).
    SECONDS_SQL = STAGES.transform_values do |(from, to)|
      "CASE WHEN orders.#{to} >= orders.#{from} THEN EXTRACT(EPOCH FROM orders.#{to} - orders.#{from}) END"
    end.freeze
    ORDER_SORTS = { "placed" => "orders.placed_at" }.merge(SECONDS_SQL).freeze

    Figure = Struct.new(:average, :median, :count, keyword_init: true)
    Row = Struct.new(:key, :orders, :figures, keyword_init: true)

    def initialize(start_date, end_date, location_id: nil, order_type: nil)
      @start_date = start_date
      @end_date = end_date
      @location_id = location_id
      @order_type = order_type
    end

    def orders
      scope = SalesReportService.orders_scope(@start_date, @end_date, include_open: true, location_id: @location_id)
                                .where.not(source: "offline")
      @order_type ? scope.where(order_type: @order_type) : scope
    end

    # One row per day or branch. sort: "key" (the date; the branch name is the
    # caller's, so it passes key_name), "orders" or a stage (by its average).
    def rows(group:, sort: "key", direction: "asc", key_name: :itself.to_proc)
      column = GROUPS.fetch(group)
      rows = orders.group(Arel.sql(column)).pluck(Arel.sql(column), *figures_sql).map { |values| build_row(*values) }

      value = lambda do |row|
        case sort
        when "key" then key_name.call(row.key)
        when "orders" then row.orders
        else row.figures.fetch(sort).average
        end
      end
      # Rows with nothing measured sit last, whichever way the column is sorted.
      known, blank = rows.partition { |row| !value.call(row).nil? }
      known.sort_by!(&value)
      known.reverse! if direction == "desc"
      known + blank
    end

    # Over every order, not an average of the rows' averages.
    def totals
      build_row(nil, *orders.pick(*figures_sql))
    end

    # Orders with one extra attribute per stage, e.g. order.prep_seconds.
    def order_rows(sort: "placed", direction: "desc")
      dir = direction == "asc" ? "ASC" : "DESC"
      selects = SECONDS_SQL.map { |stage, sql| "(#{sql})::float AS #{stage}_seconds" }
      orders.includes(:location).select("orders.*", *selects)
            .order(Arel.sql("#{ORDER_SORTS.fetch(sort)} #{dir} NULLS LAST"), id: :asc)
    end

    private

    def figures_sql
      [Arel.sql("COUNT(*)")] + SECONDS_SQL.values.flat_map do |sql|
        [Arel.sql("AVG(#{sql})::float"),
         Arel.sql("PERCENTILE_CONT(0.5) WITHIN GROUP (ORDER BY #{sql})"),
         Arel.sql("COUNT(#{sql})")]
      end
    end

    def build_row(key, orders, *values)
      figures = STAGES.keys.zip(values.each_slice(3)).to_h do |stage, (average, median, count)|
        [stage, Figure.new(average: average, median: median, count: count.to_i)]
      end
      Row.new(key: key, orders: orders.to_i, figures: figures)
    end
  end
end
