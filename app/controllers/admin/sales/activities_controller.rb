# frozen_string_literal: true

module Admin
  module Sales
    # Sales → Activities: every contact reps logged, across customers or leads,
    # by day and by rep (see ::Sales::ActivitiesReport). Only where the
    # distribution sales area exists; needs leads:view, the permission every
    # sales role that logs contacts already holds.
    class ActivitiesController < Admin::BaseController
      PERMISSION = "leads:view"
      PAGE_SIZE = 50

      before_action :require_sales_area
      before_action :require_permission

      def index
        @leads_enabled = Current.company.feature_enabled?(:leads)
        @from = date_param(:from) || Date.current
        @to = date_param(:to) || Date.current
        @from, @to = @to, @from if @from > @to

        @report = ::Sales::ActivitiesReport.new(
          user: current_user,
          kind: (@leads_enabled ? params[:kind] : "customers"),
          from: @from, to: @to,
          rep_id: params[:rep], activity_type: params[:type], search: params[:search],
          sort: params[:sort], direction: params[:dir]
        )
        @rep_rows = @report.by_rep
        @pagy, @activities = pagy(:offset, @report.rows, limit: PAGE_SIZE, count: @report.count)
        @limited = ::Sales::OwnershipScope.for(current_user).limited?
        @reps = rep_choices unless @limited
      end

      private

      # People who work leads/customers, not the whole staff list.
      def rep_choices
        User.where(company_id: Current.company.id).active.order(:name).select { |user| user.can?(PERMISSION) }
      end

      def date_param(key)
        Date.iso8601(params[key].to_s)
      rescue ArgumentError
        nil
      end

      def require_sales_area
        return if ::Sales::OwnershipScope.applies_to?(Current.company)

        flash[:alert] = t("flash.feature_unavailable", default: "That feature isn't available for your business type.")
        redirect_to admin_root_path
      end

      def require_permission
        return if current_user.can?(PERMISSION)

        flash[:alert] = t("flash.access_denied")
        redirect_to admin_root_path
      end
    end
  end
end
