# frozen_string_literal: true

module Admin
  module Accounting
    # Client insights for a restaurant, from completed orders that carry a
    # customer (Sales::CustomerInsightsService, source: :orders): new /
    # returning / won back / lost customers by month, cohorts, at-risk regulars
    # and top customers. Filterable by order type. No salesperson: restaurants
    # have none.
    class CustomerInsightsController < BaseController
      include CustomerInsightsReport

      before_action { require_feature!(:menu) }

      private

      def build_insights_service
        @order_type = params[:order_type] if Order::ORDER_TYPES.include?(params[:order_type])
        ::Sales::CustomerInsightsService.new(@start_month, @end_month, source: :orders, order_type: @order_type)
      end

      def insights_path(params = {}) = admin_accounting_customer_insights_path(params)
    end
  end
end
