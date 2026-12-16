# frozen_string_literal: true

module Admin
  module Customers
    # Customers > At risk: clients who usually buy regularly but are overdue, or
    # stopped recently — the same list as the At risk tab of Client insights
    # (Sales::CustomerInsightsService#at_risk). A sales rep sees only the
    # clients assigned to them (they reach no reports, so this is where they
    # see it); the owner and see-all managers see every client and can pick
    # one salesperson, or the unassigned ones.
    #
    # Tabs split the list by who has worked on it (::Sales::AtRiskWork): not
    # contacted, in progress, decided, and lost (which leaves "all"). The
    # owner and see-all managers also get a by-salesperson tab. Reps log a
    # contact or a decision from each row; the list sits in a Turbo Frame so
    # the page keeps its scroll.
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
        rows = service.new(today, today, rep: rep).at_risk(lost_after: @lost_after, within: @within)
        @work = ::Sales::AtRiskWork.for_rows(rows)
        @at_risk = rows.reject { |row| @work[row.customer.id].state == "lost" }
        @lost_rows = ::Sales::AtRiskWork.lost_rows(scoped_customers(rep))

        @tabs = ::Sales::AtRiskWork::TABS.dup
        @tabs << "by_rep" if @salespeople && @rep.blank?
        @tab = params[:state].presence_in(@tabs) || "all"
        @counts = tab_counts
        @can_log = current_user.can?(CustomerActivitiesController::PERMISSION) &&
                   ::Sales::OwnershipScope.applies_to?(Current.company)

        case @tab
        when "lost"
          @reason_counts = @lost_rows.map { |row| row.decision.lost_reason }.tally
          @reason = params[:reason].presence_in(::CustomerActivity::LOST_REASONS)
          @lost_rows = @lost_rows.select { |row| row.decision.lost_reason == @reason } if @reason
        when "by_rep"
          @rep_rows = rep_rows
        else
          @rows = @tab == "all" ? @at_risk : @at_risk.select { |row| @work[row.customer.id].state == @tab }
        end
      end

      private

      # The same clients the at-risk list reads, for the Lost tab.
      def scoped_customers(rep)
        return Customer.kept if rep.blank?

        Customer.kept.where(assigned_user_id: rep == ::Sales::CustomerInsightsService::UNASSIGNED ? nil : rep)
      end

      def tab_counts
        states = @at_risk.map { |row| @work[row.customer.id].state }.tally
        { "all" => @at_risk.size, "lost" => @lost_rows.size }
          .merge(%w[not_contacted in_progress decided].index_with { |state| states[state].to_i })
      end

      # One row per salesperson (nil = unassigned): their clients in each tab.
      def rep_rows
        counts = Hash.new { |h, k| h[k] = Hash.new(0) }
        @at_risk.each { |row| counts[row.customer.assigned_user_id][@work[row.customer.id].state] += 1 }
        @lost_rows.each { |row| counts[row.customer.assigned_user_id]["lost"] += 1 }
        names = @salespeople.to_h { |user| [user.id, user.name] }
        names.merge!(User.unscoped.where(id: counts.keys.compact - names.keys).pluck(:id, :name).to_h)

        counts.map { |id, by_state| { user_id: id, name: names[id], counts: by_state } }
          .sort_by { |row| [row[:user_id] ? 0 : 1, -row[:counts]["not_contacted"], row[:name].to_s] }
      end

      def require_customers_access
        return if current_user.can?("customers:manage")

        flash[:alert] = t("flash.access_denied")
        redirect_to admin_root_path
      end
    end
  end
end
