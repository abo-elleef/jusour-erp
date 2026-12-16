# frozen_string_literal: true

module Admin
  module Sales
    # Funnel, drop-off, and rep-performance reporting on the lead pipeline — split
    # out from the general sales reports page since it isn't about sales
    # documents at all. Opens with reports:sales (SalesReportsAccess), not the
    # leads keys, so a rep can work leads without seeing the leaderboard.
    #
    # All three tabs are cheap aggregate queries (COUNT/GROUP, not raw row
    # dumps), so unlike the general sales reports page they're computed eagerly
    # and switched client-side rather than lazy-loaded per tab.
    class LeadReportsController < Admin::BaseController
      include SalesReportsAccess

      include SessionDateRange

      before_action { require_feature!(:leads) }

      def index
        parse_date_range(default_start: 30.days.ago.to_date)
        # A rep without sales:see_all reads their own leads only.
        @service = ::Sales::LeadsReportService.new(@start_date, @end_date,
          leads: ::Sales::OwnershipScope.for(current_user).leads)
      end
    end
  end
end
