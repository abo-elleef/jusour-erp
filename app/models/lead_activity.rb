# frozen_string_literal: true

# One entry in a lead's timeline: a rep-logged touchpoint (call/whatsapp/email/
# meeting/note) or a system-logged stage/assignment change (see Lead's
# #change_stage!/#reassign!/#convert!/#mark_lost!). Not tenant-scoped directly —
# always reached through its lead, which is.
class LeadActivity < ApplicationRecord
  LOGGABLE_TYPES = TimelineActivity::LOGGABLE_TYPES
  ACTIVITY_TYPES = (LOGGABLE_TYPES + %w[stage_change assignment_change]).freeze
  CORRECTABLE_TYPES = LOGGABLE_TYPES

  include TimelineActivity

  belongs_to :lead

  # next_follow_up_on: the follow-up date this contact set — the one the rep
  # picked on the log form, or, left blank, the cadence (occurred day +
  # Setting.lead_follow_up_every_days). Stored for the Activities page; NULL on
  # rows from before 2026-12-10, on system entries and on closed leads.
  before_create :default_next_follow_up_on
  after_create :move_subject_follow_up

  # The date the log form pre-fills for this lead.
  def self.suggested_next_follow_up(lead, contact_on = Date.current)
    return unless lead.open?

    Lead.next_follow_up_date_after(contact_on)
  end

  # A rep-logged contact moves the lead's next follow-up; system entries
  # (stage/assignment changes) never do, and closed leads keep none.
  def move_subject_follow_up
    return unless loggable? && lead.open?

    date = next_follow_up_on
    return if date.nil? || date == lead.next_follow_up_at

    # update_attribute: audited like any lead change, but an old lead that
    # fails a newer validation must not block logging the contact.
    lead.update_attribute(:next_follow_up_at, date)
  end

  private

  def default_next_follow_up_on
    if loggable? && lead.open?
      self.next_follow_up_on ||= self.class.suggested_next_follow_up(lead, occurred_at.in_time_zone.to_date)
    else
      self.next_follow_up_on = nil
    end
  end
end
