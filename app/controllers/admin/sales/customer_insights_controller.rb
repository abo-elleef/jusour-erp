# frozen_string_literal: true

module Admin
  module Sales
    # How the client base moves month to month — see Sales::CustomerInsightsService
    # for what new / returning / won back / lost mean.
    #
    # The monthly table is computed on the page itself; every other section is a
    # lazy Turbo Frame (?section=...), and the clients behind a number of the
    # monthly table load into a frame under it (?section=members&kind=&month=),
    # so clicking a number keeps the reader where they were.
    class CustomerInsightsController < BaseController
      include SalesReportsAccess

      SECTIONS = %w[cohorts at_risk top new_clients members].freeze
      DEFAULT_MONTHS = 12

      def index
        @end_month = parse_month(params[:end_month]) || Date.current.beginning_of_month
        @start_month = parse_month(params[:start_month]) || @end_month.advance(months: -(DEFAULT_MONTHS - 1))
        @start_month, @end_month = @end_month, @start_month if @start_month > @end_month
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

        @service = ::Sales::CustomerInsightsService.new(@start_month, @end_month,
          customer_type: @customer_type, ownership: ownership, rep: @rep)

        if SECTIONS.include?(params[:section])
          render_section(params[:section])
        else
          @rows = @service.monthly
          @totals = @service.monthly_totals
        end
      end

      private

      def render_section(section)
        case section
        when "cohorts" then render partial: "cohorts_section", locals: { rows: @service.cohorts }
        when "at_risk"
          lost_after = params[:lost_after].to_i
          lost_after = ::Sales::CustomerInsightsService::LOST_AFTER_MONTHS unless
            ::Sales::CustomerInsightsService::AT_RISK_LOST_AFTER_CHOICES.include?(lost_after)
          within = params[:within].to_i
          within = ::Sales::CustomerInsightsService::AT_RISK_WITHIN_MONTHS unless
            ::Sales::CustomerInsightsService::AT_RISK_WITHIN_CHOICES.include?(within)
          render partial: "at_risk_section",
            locals: { rows: @service.at_risk(lost_after: lost_after, within: within), lost_after: lost_after, within: within }
        when "top" then render partial: "top_section", locals: { data: @service.concentration }
        when "new_clients" then render partial: "new_clients_section", locals: { data: @service.new_client_breakdowns }
        when "members"
          kind = params[:kind] if ::Sales::CustomerInsightsService::KINDS.include?(params[:kind])
          month = parse_month(params[:month])
          return head(:bad_request) unless kind && month

          render partial: "members_section", locals: { kind: kind, month: month, rows: @service.members(kind, month) }
        end
      end

      # "2026-05" (what <input type="month"> sends) → 2026-05-01.
      def parse_month(value)
        return unless value.to_s.match?(/\A\d{4}-\d{2}\z/)

        Date.strptime(value, "%Y-%m")
      rescue Date::Error
        nil
      end
    end
  end
end
