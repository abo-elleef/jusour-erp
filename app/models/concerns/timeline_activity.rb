# frozen_string_literal: true

# Shared by the timeline entry models (LeadActivity, CustomerActivity): a
# rep-logged touchpoint — call/whatsapp/email/meeting/note — that needs a note,
# stamped with when it happened. Each model lists its own ACTIVITY_TYPES (the
# loggable ones plus any it logs itself, e.g. a lead's stage changes).
module TimelineActivity
  extend ActiveSupport::Concern

  LOGGABLE_TYPES = %w[call whatsapp email meeting note].freeze

  # What a rep may correct after logging (Sales::ActivityCorrection). Every
  # change is audited as [old, new], which is the activity's edit history.
  AUDITED_FIELDS = %w[activity_type lost_reason note next_follow_up_on].freeze

  included do
    audited only: AUDITED_FIELDS, on: %i[update]

    belongs_to :user, optional: true
    # The coaching thread under this entry (ActivityComment).
    has_many :comments, -> { chronological }, class_name: "ActivityComment", as: :commentable,
      inverse_of: :commentable, dependent: :destroy

    validates :activity_type, inclusion: { in: ->(record) { record.class::ACTIVITY_TYPES } }
    validates :note, presence: true, if: :loggable?

    before_validation :default_occurred_at

    scope :recent, -> { order(occurred_at: :desc, created_at: :desc) }
  end

  def loggable? = LOGGABLE_TYPES.include?(activity_type)

  # Logged by a person, so they may correct it; system entries never are.
  def correctable? = self.class::CORRECTABLE_TYPES.include?(activity_type)

  def edited? = edited_at.present?

  # The lead or customer this entry is on.
  def subject_record
    is_a?(LeadActivity) ? lead : customer
  end

  private

  def default_occurred_at
    self.occurred_at ||= Time.current
  end
end
