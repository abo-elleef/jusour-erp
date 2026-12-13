# frozen_string_literal: true

module Admin
  module Sales
    # How the client base moves month to month, from invoices — see
    # Sales::CustomerInsightsService for what new / returning / won back / lost
    # mean, and CustomerInsightsReport for the page.
    class CustomerInsightsController < BaseController
      include SalesReportsAccess
      include CustomerInsightsReport

      private

      def build_insights_service
        @customer_type = params[:customer_type] if Customer::CUSTOMER_TYPES.include?(params[:customer_type])

        ownership = ::Sales::OwnershipScope.for(current_user)
        # A manager can read one salesperson's clients (or the unassigned
        # ones), as on the customers page. Reps never get here
        # (SalesReportsAccess); they use Customers > At risk.
        if ownership.manages_assignment?
          @salespeople = User.where(company_id: Current.company.id).active.order(:name)
          @rep = params[:assigned_user_id].presence
          @rep = nil unless @rep == ::Sales::CustomerInsightsService::UNASSIGNED || @salespeople.exists?(id: @rep)
        end

        ::Sales::CustomerInsightsService.new(@start_month, @end_month,
          customer_type: @customer_type, ownership: ownership, rep: @rep)
      end

      def insights_path(params = {}) = admin_sales_customer_insights_path(params)
    end
  end
end
