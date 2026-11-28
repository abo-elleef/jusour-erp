# frozen_string_literal: true

module ActivityComments
  # Who may write in the comment thread under a lead or customer activity.
  # Seeing the thread is never decided here: it shows wherever the activity
  # does, and controllers only reach activities through Sales::OwnershipScope.
  #
  #   Coach (owner, or sales:coach) — comments on any activity they can see,
  #     starting a thread or adding to one.
  #   Anyone else — replies only, once a thread exists, and only on an
  #     activity they logged or on a lead/customer assigned to them.
  #   Edit / delete — your own comments only.
  class Policy
    PERMISSION = "sales:coach"

    attr_reader :user

    def initialize(user)
      @user = user
    end

    def coach?
      return @coach if defined?(@coach)

      @coach = user.present? && (user.owner? || user.can?(PERMISSION))
    end

    def can_comment?(activity)
      return false if user.nil?
      return true if coach?

      activity.comments.any? && involved?(activity)
    end

    def can_change?(comment)
      user.present? && comment.user_id == user.id
    end

    private

    def involved?(activity)
      activity.user_id == user.id || activity.subject_record&.assigned_user_id == user.id
    end
  end
end
