# frozen_string_literal: true

module Admin
  module Customers
    # Customers > At risk: clients who usually buy regularly but are overdue, or
    # stopped recently — the same list as the At risk tab of Client insights
    # (Sales::CustomerInsightsService#at_risk). A sales rep sees only the
    # clients assigned to them (they reach no reports, so this is where they
    # see it); the owner and see-all managers see every client and can pick
    # one salesperson, or the unassigned ones.
    class AtRiskController < Admin::BaseController
      before_action { require_feature!(:ar_credit_sales) }
      before_action :require_customers_access

      def index
        service = ::Sales::CustomerInsightsService
        @lost_after = params[:lost_after].to_i
        @lost_after = service::LOST_AFTER_MONTHS unless service::AT_RISK_LOST_AFTER_CHOICES.include?(@lost_after)
        @within = params[:within].to_i
        @within = service::AT_RISK_WITHIN_MONTHS unless service::AT_RISK_WITHIN_CHOICES.include?(@within)

        if ::Sales::OwnershipScope.for(current_user).manages_assignment?
          @salespeople = User.where(company_id: Current.company.id).active.order(:name)
          @rep = params[:assigned_user_id].presence
          @rep = nil unless @rep == service::UNASSIGNED || @salespeople.exists?(id: @rep)
          rep = @rep
        else
          rep = current_user.id
        end

        today = Date.current
        @rows = service.new(today, today, rep: rep).at_risk(lost_after: @lost_after, within: @within)
      end

      private

      def require_customers_access
        return if current_user.can?("customers:manage")

        flash[:alert] = t("flash.access_denied")
        redirect_to admin_root_path
      end
    end
  end
end
