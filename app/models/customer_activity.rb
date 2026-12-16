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
  # customer_deleted / customer_restored: Customer#soft_delete and #restore!.
  # at_risk_decision: a rep closed an at-risk client (Customers > At risk)
  # with an outcome — see OUTCOMES. Not a contact: the Activities page and the
  # "worked on" rule count only LOGGABLE_TYPES.
  DECISION_TYPE = "at_risk_decision"
  ACTIVITY_TYPES = (LOGGABLE_TYPES + TICKET_TYPES + %w[assignment_change customer_merge customer_deleted customer_restored] + [DECISION_TYPE]).freeze
  CORRECTABLE_TYPES = (LOGGABLE_TYPES + [DECISION_TYPE]).freeze
  # will_order_again: the client says they will order on a date (the follow-up
  # moves there). paused: seasonal or closed for a while, until a date. lost:
  # gone, with one of LOST_REASONS (other needs a note); the follow-up is
  # cleared. A lost client who buys again is a normal client: a decision only
  # counts while it is newer than the client's last purchase.
  OUTCOMES = %w[will_order_again paused lost].freeze
  DATED_OUTCOMES = %w[will_order_again paused].freeze
  LOST_REASONS = %w[price competitor product_quality service_delivery closed_down no_longer_needed
                    not_responding other].freeze

  include TimelineActivity

  belongs_to :customer
  belongs_to :ticket, optional: true

  scope :decisions, -> { where(activity_type: DECISION_TYPE) }

  validates :outcome, inclusion: { in: OUTCOMES }, if: :decision?
  validates :outcome, :lost_reason, absence: true, unless: :decision?
  validates :lost_reason, inclusion: { in: LOST_REASONS }, if: :lost?
  validates :lost_reason, absence: true, if: -> { decision? && !lost? }
  validates :note, presence: true, if: -> { lost? && lost_reason == "other" }
  validates :next_follow_up_on, presence: true, if: -> { decision? && DATED_OUTCOMES.include?(outcome) }
  validate :decision_date_not_past, if: :next_follow_up_on_changed?

  # next_follow_up_on: the follow-up date this contact set — the one the rep
  # picked on the log form, or, left blank, the cadence (contact day +
  # Setting.customer_follow_up_every_days). Stored so the Activities page can
  # show what was agreed at each contact; NULL on rows from before 2026-12-10
  # and on ticket/assignment entries.
  before_create :default_next_follow_up_on
  after_create :move_subject_follow_up

  def decision? = activity_type == DECISION_TYPE
  def lost? = decision? && outcome == "lost"

  # The date the log form pre-fills.
  def self.suggested_next_follow_up(contact_on = Date.current)
    Customer.next_follow_up_date_after(contact_on)
  end

  # A rep-logged contact or an at-risk decision moves the customer's next
  # follow-up (a lost decision clears it); ticket and assignment entries never
  # do.
  def move_subject_follow_up
    return customer.update_column(:next_follow_up_at, nil) if lost? && customer.next_follow_up_at
    return unless loggable? || decision?

    date = next_follow_up_on
    return if date.nil? || date == customer.next_follow_up_at

    # An old customer that fails a newer validation must not block logging.
    customer.update_column(:next_follow_up_at, date)
  end

  private

  def default_next_follow_up_on
    return self.next_follow_up_on = nil if lost?
    return if decision?

    if loggable?
      self.next_follow_up_on ||= self.class.suggested_next_follow_up(occurred_at.in_time_zone.to_date)
    else
      self.next_follow_up_on = nil
    end
  end

  def decision_date_not_past
    return unless decision? && next_follow_up_on && next_follow_up_on < Date.current

    errors.add(:next_follow_up_on, :invalid)
  end
end
