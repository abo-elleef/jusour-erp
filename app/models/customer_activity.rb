# frozen_string_literal: true

# One entry in a customer's own timeline: a rep-logged touchpoint (call/
# whatsapp/email/meeting/note) after the customer exists — the twin of
# LeadActivity for the life after Lead#convert! — or a system entry for one of
# the customer's tickets being opened, resolved, closed or reopened (written by
# Ticket, linking to it). Not tenant-scoped directly — always reached through
# its customer, which is.
class CustomerActivity < ApplicationRecord
  LOGGABLE_TYPES = TimelineActivity::LOGGABLE_TYPES
  TICKET_TYPES = %w[ticket_opened ticket_resolved ticket_closed ticket_reopened].freeze
  # assignment_change: the customer was handed to a new salesperson when the
  # old one retired (Staff::Handovers::Customers). customer_merge: a duplicate
  # customer was merged into this one (Customers::Merge).
  ACTIVITY_TYPES = (LOGGABLE_TYPES + TICKET_TYPES + %w[assignment_change customer_merge]).freeze

  include TimelineActivity

  belongs_to :customer
  belongs_to :ticket, optional: true

  # next_follow_up_on: the follow-up date this contact set — the one the rep
  # picked on the log form, or, left blank, the cadence (contact day +
  # Setting.customer_follow_up_every_days). Stored so the Activities page can
  # show what was agreed at each contact; NULL on rows from before 2026-12-10
  # and on ticket/assignment entries.
  before_create :default_next_follow_up_on
  after_create :move_customer_follow_up

  # The date the log form pre-fills.
  def self.suggested_next_follow_up(contact_on = Date.current)
    Customer.next_follow_up_date_after(contact_on)
  end

  private

  def default_next_follow_up_on
    if loggable?
      self.next_follow_up_on ||= self.class.suggested_next_follow_up(occurred_at.in_time_zone.to_date)
    else
      self.next_follow_up_on = nil
    end
  end

  # A rep-logged contact moves the customer's next follow-up; ticket and
  # assignment entries never do.
  def move_customer_follow_up
    return unless loggable?

    date = next_follow_up_on
    return if date.nil? || date == customer.next_follow_up_at

    # An old customer that fails a newer validation must not block logging.
    customer.update_column(:next_follow_up_at, date)
  end
end
