# frozen_string_literal: true

module ActivityComments
  # Tells the people in a thread about a new comment ("activity_commented"):
  # whoever logged the activity, the rep the lead/customer is assigned to, and
  # everyone who already commented — never the comment's own author, and only
  # active users. Live push and the alert/popup/quiet level come from
  # Notification and Notifications::Levels like every other kind.
  class NotifyService
    MESSAGE_KEY = "activity_commented"
    EXCERPT_LENGTH = 80

    def self.commented(comment)
      new(comment).call
    end

    def initialize(comment)
      @comment = comment
      @activity = comment.commentable
      @subject = @activity.subject_record
    end

    def call
      recipients.each { |user| deliver(user) }
    end

    private

    def recipients
      people = [@activity.user, @subject&.assigned_user] +
        @activity.comments.includes(:user).map(&:user)
      people.compact.uniq(&:id).select { |u| u.active? && u.id != @comment.user_id }
    end

    def deliver(user)
      ::Notification.deliver!(
        recipient: user, company: @subject.company, notification_type: "sales",
        params: { message_key: MESSAGE_KEY,
                  message_params: { by: @comment.user.name.to_s, name: @subject.name.to_s,
                                    excerpt: @comment.body.squish.truncate(EXCERPT_LENGTH) },
                  path: target_path }.deep_stringify_keys
      )
    end

    # A converted lead's history lives on its customer's page too; a rep who
    # owns that customer may not own the old lead, so send them there.
    def target_path
      helpers = Rails.application.routes.url_helpers
      anchor = ActionView::RecordIdentifier.dom_id(@activity)
      case @activity
      when ::CustomerActivity
        helpers.admin_customer_path(@subject, tab: "activity", anchor: anchor)
      when ::LeadActivity
        if @subject.customer_id
          helpers.admin_customer_path(@subject.customer_id, tab: "lead_history", anchor: anchor)
        else
          helpers.admin_sales_lead_path(@subject, tab: "activity", anchor: anchor)
        end
      end
    end
  end
end
