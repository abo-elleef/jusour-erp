# frozen_string_literal: true

module DayReview
  module Doors
    # POS sales of the day. Figures come from Accounting::SalesReportService and
    # voids/refunds from Accounting::SalesPerformanceService, so every number
    # matches the Sales report and the Sales performance exceptions tab for the
    # same day and branch.
    class Sales < Door
      door key: "sales", permission: "accounting:reports", feature: :menu

      # Orders that reached the till: drafts never count, nor a draft that was
      # cancelled before it ever got a number.
      FILTERS = %w[all completed open cancelled discounted edited exceptions].freeze
      # Net = subtotal − discounts, the Sales report's definition (order totals
      # also carry tax and the driver's delivery fee).
      NET_SQL = ::Accounting::RevenueCalculator::ORDER_NET_SALES
      SORTS = { "time" => "orders.placed_at", "total" => NET_SQL }.freeze

      def figures
        summary = sales_report.summary
        [
          figure(:net_sales, summary[:net_sales_cents], :money),
          figure(:orders, summary[:order_count]),
          figure(:avg_ticket, summary[:average_ticket_cents], :money),
          figure(:discounts, summary[:discount_cents], :money)
        ]
      end

      def flags
        exceptions = performance.exceptions_summary
        [
          flag(:voids, exceptions[:void][:count], cents: exceptions[:void][:cents], filter: "exceptions"),
          flag(:refunds, exceptions[:refund][:count], cents: exceptions[:refund][:cents], filter: "exceptions"),
          flag(:open_orders, orders_for("open").count, filter: "open"),
          flag(:edited_orders, orders_for("edited").count, filter: "edited")
        ].select { |f| f.count.positive? }
      end

      def filters = FILTERS

      def exceptions?(filter) = filter == "exceptions"

      def rows(filter:, sort: nil, direction: nil)
        dir = direction == "asc" ? "ASC" : "DESC"
        if exceptions?(filter)
          return performance.exceptions(sort: sort == "total" ? "amount" : "created_at", direction: dir.downcase)
        end

        orders_for(filter).includes(:user, :location)
          .reorder(Arel.sql("#{SORTS.fetch(sort, SORTS['time'])} #{dir} NULLS LAST"), Arel.sql("orders.id DESC"))
      end

      def totals(filter:)
        if exceptions?(filter)
          s = performance.exceptions_summary
          { cents: s[:void][:cents] + s[:refund][:cents] }
        else
          scope = orders_for(filter)
          { cents: scope.sum(Arel.sql(NET_SQL)).to_i, discount_cents: scope.sum(:discount_cents).to_i }
        end
      end

      private

      def sales_report
        @sales_report ||= ::Accounting::SalesReportService.new(date, date, location_id: location_ids)
      end

      def performance
        @performance ||= ::Accounting::SalesPerformanceService.new(date, date, location_id: location_ids)
      end

      def orders_for(filter)
        base = scope_to_branches(Order.on_date(date).where.not(status: "draft"))
          .where.not(status: "cancelled", order_number: nil)
        case filter
        when "completed" then base.where(status: "completed")
        when "open" then base.where(status: Order::PLACED_STATUSES)
        when "cancelled" then base.where(status: "cancelled")
        when "discounted" then base.where(status: "completed").where("orders.discount_cents > 0")
        when "edited" then base.where("orders.edit_count > 0")
        else base
        end
      end
    end
  end
end
