# frozen_string_literal: true

# A report page opens with its Reports page group's permission
# ("reports:<group>", see ReportsHub), whatever area of the app it lives in.
# Include it in a report controller that does not get the check from its base
# (Admin::Accounting::BaseController asks ReportsHub itself).
module ReportSectionAccess
  extend ActiveSupport::Concern

  included do
    before_action :authorize_report_section!
  end

  private

  def authorize_report_section!
    permission = ReportsHub.permission_for(controller_path, action_name)
    raise Pundit::NotAuthorizedError if permission.nil? || !current_user.can?(permission)
  end
end
