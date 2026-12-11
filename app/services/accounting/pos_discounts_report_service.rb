# frozen_string_literal: true

module Accounting
  # Cashier discounts given at the register (OrderDiscount.cashier) on the orders
  # the Sales report counts (SalesReportService.orders_scope): who gave what, on
  # which order, how much and why. Two views:
  #   orders   — one row per discounted order
  #   cashiers — one row per cashier: orders, discount given, its share of those
  #              orders' items, and how many went above the limit
  class PosDiscountsReportService
    GROUPS = %w[orders cashiers].freeze
    ORDER_SORTS = %w[date amount percent cashier].freeze
    CASHIER_SORTS = %w[name count amount percent above_limit].freeze

    # What the discount was taken from: the items after promos and coupons.
    BASE_SQL = <<~SQL.squish.freeze
      GREATEST(orders.subtotal_cents - COALESCE((SELECT SUM(other.amount_cents) FROM order_discounts other
        WHERE other.order_id = orders.id AND other.applied_by_id IS NULL), 0), 0)
    SQL
    PERCENT_SQL = "COALESCE(order_discounts.amount_cents * 100.0 / NULLIF(#{BASE_SQL}, 0), 0)".freeze

    CashierRow = Struct.new(:user, :count, :amount_cents, :base_cents, :above_limit, keyword_init: true) do
      def percent
        base_cents.positive? ? amount_cents * 100.0 / base_cents : 0
      end
    end

    def initialize(start_date, end_date, location_id: nil, include_open: false, cashier_id: nil, above_limit: false)
      @start_date = start_date
      @end_date = end_date
      @location_id = location_id
      @include_open = include_open
      @cashier_id = cashier_id
      @above_limit = above_limit
    end

    # Each discount carries base_cents and effective_percent (selected).
    def discounts(sort: "date", direction: "desc")
      dir = direction == "asc" ? "ASC" : "DESC"
      order_sql =
        case sort
        when "amount" then "order_discounts.amount_cents #{dir}"
        when "percent" then "effective_percent #{dir}"
        when "cashier" then "users.name #{dir}"
        else "COALESCE(orders.placed_at, orders.created_at) #{dir}"
        end
      scope.joins(:applied_by)
        .select("order_discounts.*", "#{BASE_SQL} AS base_cents", "#{PERCENT_SQL} AS effective_percent")
        .includes(:applied_by, order: :location)
        .order(Arel.sql(order_sql), Arel.sql("order_discounts.id"))
    end

    def cashier_rows(sort: "amount", direction: "desc")
      grouped = scope.group(:applied_by_id).pluck(
        :applied_by_id, Arel.sql("COUNT(*)"), Arel.sql("SUM(order_discounts.amount_cents)"),
        Arel.sql("SUM(#{BASE_SQL})"), Arel.sql("COUNT(*) FILTER (WHERE order_discounts.pin_approved)")
      )
      users = User.unscoped.where(id: grouped.map(&:first)).index_by(&:id)
      rows = grouped.map do |id, count, amount, base, above|
        CashierRow.new(user: users[id], count: count, amount_cents: amount.to_i, base_cents: base.to_i, above_limit: above)
      end
      sorted = rows.sort_by do |r|
        case sort
        when "name" then r.user&.name.to_s.downcase
        when "count" then r.count
        when "percent" then r.percent
        when "above_limit" then r.above_limit
        else r.amount_cents
        end
      end
      direction == "asc" ? sorted : sorted.reverse
    end

    # { count:, amount_cents:, base_cents:, above_limit: } over everything shown.
    def totals
      count, amount, base, above = scope.pick(
        Arel.sql("COUNT(*)"), Arel.sql("COALESCE(SUM(order_discounts.amount_cents), 0)"),
        Arel.sql("COALESCE(SUM(#{BASE_SQL}), 0)"), Arel.sql("COUNT(*) FILTER (WHERE order_discounts.pin_approved)")
      )
      { count: count.to_i, amount_cents: amount.to_i, base_cents: base.to_i, above_limit: above.to_i }
    end

    # The people who gave a discount in the range, for the cashier filter.
    def cashier_options
      ids = base_scope.distinct.pluck(:applied_by_id)
      User.unscoped.where(id: ids).order(:name).pluck(:name, :id)
    end

    private

    def base_scope
      orders = SalesReportService.orders_scope(@start_date, @end_date, include_open: @include_open, location_id: @location_id)
      OrderDiscount.cashier.joins(:order).merge(orders)
    end

    def scope
      s = base_scope
      s = s.where(applied_by_id: @cashier_id) if @cashier_id
      s = s.where(pin_approved: true) if @above_limit
      s
    end
  end
end
