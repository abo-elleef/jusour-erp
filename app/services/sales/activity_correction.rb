# frozen_string_literal: true

module Sales
  # A rep correcting an activity they logged.
  #
  #   Who  — only the user who logged it, while they may log activities.
  #   What — type, note and follow-up date of a contact; note, date and lost
  #          reason of an at-risk decision (a different outcome is a new
  #          decision). Never when it happened or who logged it: the Activities
  #          page and the at-risk rules count on those.
  #
  # Every change is kept in audits and stamps edited_at. A corrected follow-up
  # date also moves the lead's / customer's own follow-up, but only while that
  # is still the date this activity set: not after a later contact, and not
  # after someone changed it by hand.
  class ActivityCorrection
    PERMISSION = "leads:manage"

    attr_reader :user, :activity

    def initialize(user, activity)
      @user = user
      @activity = activity
    end

    def allowed?
      user.present? && activity.user_id == user.id && activity.correctable? && user.can?(PERMISSION)
    end

    def fields
      @fields ||= [
        (:activity_type if activity.loggable?),
        (:lost_reason if lost?),
        :note,
        (:next_follow_up_on if follow_up?)
      ].compact
    end

    # false with activity.errors when it doesn't validate. Saving the same
    # values is fine and doesn't count as an edit.
    def save(params)
      sets_follow_up = sets_current_follow_up?
      had_follow_up = activity.next_follow_up_on.present?
      assign(params)
      return true unless activity.changed?

      date_changed = activity.next_follow_up_on_changed?
      activity.edited_at = Time.current
      activity.valid?
      activity.errors.add(:next_follow_up_on, :blank) if had_follow_up && activity.next_follow_up_on.nil? && !activity.errors.include?(:next_follow_up_on)
      return false if activity.errors.any?

      activity.transaction do
        activity.save!
        activity.move_subject_follow_up if date_changed && sets_follow_up
      end
      true
    end

    private

    def lost? = activity.try(:lost?) || false

    # A lost client and a closed lead have no next follow-up.
    def follow_up?
      return false if lost?

      activity.is_a?(LeadActivity) ? activity.lead.open? : true
    end

    def assign(params)
      fields.each do |field|
        next unless params.key?(field)

        value = params[field].to_s
        if field == :note
          # Browsers send CRLF; that alone is not an edit.
          value = value.gsub("\r\n", "\n").strip
          next if value == activity.note.to_s.gsub("\r\n", "\n").strip
        elsif field == :activity_type
          value = value.presence_in(TimelineActivity::LOGGABLE_TYPES)
        end
        activity[field] = value.presence
      end
    end

    def sets_current_follow_up?
      subject = activity.subject_record
      subject.next_follow_up_at == activity.next_follow_up_on && latest?
    end

    def latest?
      siblings = activity.is_a?(LeadActivity) ? LeadActivity.where(lead_id: activity.lead_id) : CustomerActivity.where(customer_id: activity.customer_id)
      siblings.where(activity_type: activity.class::CORRECTABLE_TYPES).recent.pick(:id) == activity.id
    end
  end
end
