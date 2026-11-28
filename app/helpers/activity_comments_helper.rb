# frozen_string_literal: true

# The comment thread under lead/customer timeline entries (ActivityComment).
module ActivityCommentsHelper
  # One policy per request: the timeline asks it for every entry.
  def activity_comment_policy
    @activity_comment_policy ||= ::ActivityComments::Policy.new(current_user)
  end

  def activity_comments_path_for(activity)
    kind = activity.is_a?(::LeadActivity) ? "lead" : "customer"
    admin_sales_activity_comments_path(activity_kind: kind, activity_id: activity.id)
  end

  def activity_comment_path_for(activity, comment)
    kind = activity.is_a?(::LeadActivity) ? "lead" : "customer"
    admin_sales_activity_comment_path(comment, activity_kind: kind, activity_id: activity.id)
  end
end
