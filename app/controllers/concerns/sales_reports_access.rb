# frozen_string_literal: true

# Sales reps (users limited to their own clients, Sales::OwnershipScope#limited?)
# reach no sales report: Sales reports, Customer statements, Client insights and
# Leads reports all refuse them, even by URL. Managers and the owner are not
# limited. Reps see their at-risk clients under Customers > At risk instead.
module SalesReportsAccess
  extend ActiveSupport::Concern

  included do
    before_action :refuse_sales_reps
  end

  private

  def refuse_sales_reps
    return unless ::Sales::OwnershipScope.for(current_user).limited?

    flash[:alert] = t("flash.access_denied")
    redirect_to admin_root_path
  end
end
