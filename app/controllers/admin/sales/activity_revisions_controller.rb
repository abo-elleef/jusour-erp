# frozen_string_literal: true

module Admin
  module Sales
    # Correcting a logged activity, and the history of its corrections. Both
    # open in the shared dialog (_dialog). Who may edit, and what, is
    # ::Sales::ActivityCorrection; anyone who sees the activity may open its
    # history. Saving answers with Turbo Streams that swap just the edited
    # entry, so the page never reloads or jumps.
    class ActivityRevisionsController < Admin::BaseController
      include ReachableActivity

      before_action :require_sales_area
      before_action :set_activity
      before_action :require_lead_access
      before_action :require_editable, only: %i[edit update]

      def show
        return redirect_to(fallback_path) unless turbo_frame_request?

        render partial: "admin/sales/activity_revisions/history", locals: { activity: @activity, history: ::Sales::ActivityHistory.new(@activity) }
      end

      def edit
        return redirect_to(fallback_path) unless turbo_frame_request?

        render_form
      end

      def update
        if !correction.save(params.fetch(:activity, {}))
          return render_form(status: :unprocessable_entity) if turbo_frame_request?

          redirect_to fallback_path, alert: @activity.errors.full_messages.to_sentence
        elsif request.format.turbo_stream?
          render :update, locals: { activity: @activity, subject: @activity.subject_record }
        else
          redirect_to fallback_path, notice: t("activity_revisions.saved")
        end
      end

      private

      def correction
        @correction ||= ::Sales::ActivityCorrection.new(current_user, @activity)
      end

      def require_editable
        head :forbidden unless correction.allowed?
      end

      # As on the pages themselves: a lead's timeline needs leads:view, unless
      # it is read as a customer's lead history.
      def require_lead_access
        return unless @activity.is_a?(::LeadActivity)
        return if current_user.can?("leads:view")

        head :forbidden unless ownership.customers.exists?(originating_lead_id: @activity.lead_id)
      end

      def render_form(status: :ok)
        render partial: "admin/sales/activity_revisions/form", formats: :html, status: status,
          locals: { activity: @activity, correction: correction }
      end
    end
  end
end
