# frozen_string_literal: true

# The distribution sales reports — Sales reports, Customer statements, Client
# insights and Leads reports — open with reports:sales (ReportSectionAccess),
# not customers:manage or a leads key.
#
# Sales reps (users limited to their own clients, Sales::OwnershipScope#limited?)
# reach none of them, even by URL and even with reports:sales. Managers and the
# owner are not limited. Reps see their at-risk clients under Customers > At
# risk instead.
module SalesReportsAccess
  extend ActiveSupport::Concern

  included do
    include ReportSectionAccess

    # Admin::Sales::BaseController's customers:manage gate; the leads report
    # does not have it.
    skip_before_action :require_sales_access, raise: false
    before_action :refuse_sales_reps
  end

  private

  def refuse_sales_reps
    return unless ::Sales::OwnershipScope.for(current_user).limited?

    flash[:alert] = t("flash.access_denied")
    redirect_to admin_root_path
  end
end
