# frozen_string_literal: true

# Editing a logged activity and reading its change history (shared dialog).
module ActivityRevisionsHelper
  ACTIVITY_DIALOG_FRAME = "activity-dialog"

  def activity_revision_path_for(activity)
    admin_sales_activity_revision_path(activity_kind: activity_kind_param(activity), activity_id: activity.id)
  end

  def edit_activity_revision_path_for(activity)
    edit_admin_sales_activity_revision_path(activity_kind: activity_kind_param(activity), activity_id: activity.id)
  end

  def activity_editable?(activity)
    ::Sales::ActivityCorrection.new(current_user, activity).allowed?
  end

  # One corrected value as people read it.
  def activity_field_value(field, value)
    return t("sales.shared.em_dash") if value.blank?

    case field.to_s
    when "activity_type" then t("sales.leads.activity_types.#{value}")
    when "lost_reason" then t("customers.at_risk.lost_reasons.#{value}")
    when "next_follow_up_on" then l(value.to_date, format: :long)
    else value
    end
  end

  private

  def activity_kind_param(activity)
    activity.is_a?(::LeadActivity) ? "lead" : "customer"
  end
end
