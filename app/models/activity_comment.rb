# frozen_string_literal: true

# One comment in the thread under a lead or customer timeline entry
# (LeadActivity / CustomerActivity): a manager's feedback to the rep who
# logged it, or the rep's reply. Flat — replies to replies are just later
# comments in the same thread. Who may comment and who is told lives in
# ActivityComments::Policy and ActivityComments::NotifyService. Not
# tenant-scoped directly — always reached through its activity.
class ActivityComment < ApplicationRecord
  COMMENTABLE_TYPES = %w[LeadActivity CustomerActivity].freeze
  MAX_LENGTH = 2000

  belongs_to :commentable, polymorphic: true
  belongs_to :user

  validates :commentable_type, inclusion: { in: COMMENTABLE_TYPES }
  validates :body, presence: true, length: { maximum: MAX_LENGTH }

  scope :chronological, -> { order(:created_at, :id) }

  def edited? = edited_at.present?
end
