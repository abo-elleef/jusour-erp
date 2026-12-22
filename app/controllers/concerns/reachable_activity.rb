# frozen_string_literal: true

# Finds the lead or customer activity named by :activity_kind / :activity_id,
# only through Sales::OwnershipScope: someone else's lead or customer is a 404
# for a limited rep. Shared by the comment thread and the edit/history dialogs.
module ReachableActivity
  extend ActiveSupport::Concern

  private

  def require_sales_area
    return if ::Sales::OwnershipScope.applies_to?(Current.company)

    flash[:alert] = t("flash.feature_unavailable", default: "That feature isn't available for your business type.")
    redirect_to admin_root_path
  end

  # A lead activity is reachable through its lead, or through the customer
  # that lead became (the customer page's lead history tab).
  def set_activity
    @activity =
      if params[:activity_kind] == "lead"
        leads = ownership.leads.select(:id)
        converted = ownership.customers.where.not(originating_lead_id: nil).select(:originating_lead_id)
        ::LeadActivity.where(lead_id: leads).or(::LeadActivity.where(lead_id: converted))
      else
        ::CustomerActivity.where(customer_id: ownership.customers.select(:id))
      end.find(params[:activity_id])
  end

  def ownership
    @ownership ||= ::Sales::OwnershipScope.for(current_user)
  end

  # The page the activity lives on, for requests made outside its frame.
  def fallback_path
    subject = @activity.subject_record
    if @activity.is_a?(::CustomerActivity)
      admin_customer_path(subject, tab: "activity")
    elsif ownership.can_see_lead?(subject) || subject.customer_id.nil?
      admin_sales_lead_path(subject, tab: "activity")
    else
      admin_customer_path(subject.customer_id, tab: "lead_history")
    end
  end
end
