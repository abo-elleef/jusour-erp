# frozen_string_literal: true

module Admin
  module Sales
    # The comment thread under one lead or customer activity: a coach's
    # feedback and the rep's replies. The activity is reached only through
    # Sales::OwnershipScope, so someone else's lead or customer is a 404 for a
    # limited rep; who may write is ActivityComments::Policy. Every action
    # answers with the thread's own Turbo Frame, so the page never reloads or
    # jumps away from the activity.
    class ActivityCommentsController < Admin::BaseController
      before_action :require_sales_area
      before_action :set_activity
      before_action :set_comment, only: %i[update destroy]

      def create
        return deny unless policy.can_comment?(@activity)

        comment = @activity.comments.build(user: current_user, body: params.dig(:activity_comment, :body).to_s.strip)
        if comment.save
          ::ActivityComments::NotifyService.commented(comment)
          respond(notice: t("activity_comments.flash.added"))
        else
          respond(alert: comment.errors.full_messages.to_sentence, draft: comment.body)
        end
      end

      def update
        return deny unless policy.can_change?(@comment)

        body = params.dig(:activity_comment, :body).to_s.strip
        if body == @comment.body || @comment.update(body: body, edited_at: Time.current)
          respond(notice: t("activity_comments.flash.updated"))
        else
          respond(alert: @comment.errors.full_messages.to_sentence)
        end
      end

      def destroy
        return deny unless policy.can_change?(@comment)

        @comment.destroy!
        respond(notice: t("activity_comments.flash.deleted"))
      end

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

      def set_comment
        @comment = @activity.comments.find(params[:id])
      end

      def ownership
        @ownership ||= ::Sales::OwnershipScope.for(current_user)
      end

      def policy
        @policy ||= ::ActivityComments::Policy.new(current_user)
      end

      def deny
        respond(alert: t("flash.access_denied"), status: :forbidden)
      end

      def respond(notice: nil, alert: nil, draft: nil, status: :ok)
        if turbo_frame_request?
          @activity.comments.reset
          render partial: "admin/sales/activity_comments/thread", status: status,
            locals: { activity: @activity, policy: policy, notice: notice, alert: alert, draft: draft }
        else
          redirect_to fallback_path, notice: notice, alert: alert
        end
      end

      def fallback_path
        subject = @activity.subject_record
        if @activity.is_a?(::CustomerActivity)
          admin_customer_path(subject, tab: "activity")
        elsif ownership.can_see_lead?(subject) || subject.customer_id.nil?
          admin_sales_lead_path(subject)
        else
          admin_customer_path(subject.customer_id, tab: "lead_history")
        end
      end
    end
  end
end
