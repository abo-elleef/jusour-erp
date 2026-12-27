# frozen_string_literal: true

module Inventory
  module Reports
    # Every completed count of an item, one row per counted line: business day,
    # who counted, what the system had, what was found, the difference, what the
    # difference was worth and the reason given. Matching counts are rows too:
    # "counted and found right" is history.
    #
    # The business day is the take's own (stock_takes.business_date, set when it
    # was applied); older takes that predate it fall back to the day they were
    # completed. The value is the correction's own stamped cost (the stock row
    # the take wrote), so the past never re-prices; a match is worth 0.
    class CountHistoryService
      RESULTS = %w[all differ match].freeze
      NO_REASON = "none"
      SORTS = %w[date item variance value].freeze

      Totals = Struct.new(:count, :differ_count, :surplus_qty, :deficit_qty, :surplus_cents, :deficit_cents,
                          keyword_init: true)

      def self.day_sql
        zone = ActiveRecord::Base.connection.quote(Time.zone.tzinfo.identifier)
        "COALESCE(stock_takes.business_date, ((stock_takes.completed_at AT TIME ZONE 'UTC') AT TIME ZONE #{zone})::date)"
      end

      # Signed value of the take's correction for this line (negative = loss).
      VALUE_SQL = <<~SQL.squish
        COALESCE((SELECT SUM(ROUND(sa.quantity_delta * COALESCE(sa.unit_cost_cents, 0)))
                  FROM stock_adjustments sa
                  WHERE sa.source_type = 'StockTake' AND sa.source_id = stock_takes.id
                    AND sa.ingredient_id = stock_take_items.ingredient_id
                    AND sa.adjustment_type = 'cycle_count_correction'), 0)
      SQL

      def initialize(start_date:, end_date:, location: nil, category: nil, ingredient: nil, reason: nil,
                     result: "all", sort: "date", direction: "desc")
        @start_date = start_date.to_date
        @end_date = end_date.to_date
        @location = location
        @category = category
        @ingredient = ingredient
        @reason = reason
        @result = RESULTS.include?(result) ? result : "all"
        @sort = SORTS.include?(sort) ? sort : "date"
        @direction = direction == "asc" ? "asc" : "desc"
      end

      # StockTakeItem rows with count_day and value_cents selected, preloaded
      # for the table. Chain .limit/.offset (pagy) or .to_a.
      def rows
        filtered
          .select("stock_take_items.*", "#{self.class.day_sql} AS count_day", "#{VALUE_SQL} AS value_cents")
          .includes(:counted_unit_ref, ingredient: [:unit_ref, :count_unit_ref, { ingredient_units: :unit_ref }],
                    stock_take: %i[location user])
          .reorder(Arel.sql(order_sql))
      end

      def totals
        row = filtered.pick(
          Arel.sql("COUNT(*)"),
          Arel.sql("COUNT(*) FILTER (WHERE stock_take_items.variance <> 0)"),
          Arel.sql("COALESCE(SUM(stock_take_items.variance) FILTER (WHERE stock_take_items.variance > 0), 0)"),
          Arel.sql("COALESCE(-SUM(stock_take_items.variance) FILTER (WHERE stock_take_items.variance < 0), 0)"),
          Arel.sql("COALESCE(SUM(#{VALUE_SQL}) FILTER (WHERE stock_take_items.variance > 0), 0)"),
          Arel.sql("COALESCE(-SUM(#{VALUE_SQL}) FILTER (WHERE stock_take_items.variance < 0), 0)")
        )
        count, differ, sq, dq, sc, dc = row
        Totals.new(count: count.to_i, differ_count: differ.to_i, surplus_qty: sq.to_d, deficit_qty: dq.to_d,
                   surplus_cents: sc.to_i, deficit_cents: dc.to_i)
      end

      private

      def filtered
        scope = StockTakeItem.joins(:stock_take)
          .where(stock_takes: { company_id: Current.company.id, status: "completed" })
          .where.not(counted_quantity: nil)
          .where("#{self.class.day_sql} BETWEEN ? AND ?", @start_date, @end_date)
        scope = scope.where(stock_takes: { location_id: @location.id }) if @location
        scope = scope.where(ingredient_id: @ingredient.id) if @ingredient
        if @category
          scope = scope.where(ingredient_id: Ingredient.where(ingredient_category_id: @category.id).select(:id))
        end
        scope = case @result
                when "differ" then scope.where.not(variance: 0)
                when "match" then scope.where(variance: 0)
                else scope
                end
        if @reason == NO_REASON
          scope = scope.where(reason: nil).where.not(variance: 0)
        elsif StockTakeItem::REASONS.include?(@reason)
          scope = scope.where(reason: @reason)
        end
        scope
      end

      def order_sql
        dir = @direction.upcase
        key = case @sort
              when "item" then "(SELECT i.name FROM ingredients i WHERE i.id = stock_take_items.ingredient_id) #{dir}"
              when "variance" then "stock_take_items.variance #{dir}"
              when "value" then "#{VALUE_SQL} #{dir}"
              else "#{self.class.day_sql} #{dir}"
              end
        "#{key}, stock_takes.completed_at #{dir}, stock_take_items.id"
      end
    end
  end
end
