# frozen_string_literal: true

# A batch of main-unit conversions from the units setup page.
#   items:   [{ "ingredient_id", "unit_id" | "unit_name", "per_old_unit" }]
#   results: [{ "ingredient_id", "name", "ok", "error", "from", "to", "per_old_unit", "snaps" }]
class UnitRebaseRun < ApplicationRecord
  include Tenantable

  STATUSES = %w[queued running done failed].freeze

  belongs_to :user

  validates :status, inclusion: { in: STATUSES }
  validates :items, presence: true

  scope :recent_first, -> { order(created_at: :desc) }

  def finished? = %w[done failed].include?(status)
  def done_count = results.count { |r| r["ok"] }
  def failed_count = results.count { |r| !r["ok"] }
end
