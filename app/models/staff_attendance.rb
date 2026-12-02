# frozen_string_literal: true

# One staff member's status on one day. No row = never touched (an unpaid,
# not-counted day) — that blank encodes "not employed / off-roster". A row
# with a nil attendance_status = explicitly cleared after being set, kept
# (not destroyed) so its audit trail — who touched this day and when — stays
# attached to one stable record instead of churning row ids every time the
# day is set, cleared, and set again. See AuditLogEntry for that trail.
class StaffAttendance < ApplicationRecord
  include Tenantable

  belongs_to :user
  belongs_to :attendance_status, optional: true
  belongs_to :recorded_by, class_name: "User", optional: true

  validates :date, presence: true
  validates :user_id, uniqueness: { scope: :date }
  validate :off_days_within_monthly_limit, if: -> { attendance_status_id_changed? && attendance_status&.off? }

  scope :for_month, lambda { |month|
    month = month.to_date
    where(date: month.beginning_of_month..month.end_of_month)
  }
  scope :recorded, -> { where.not(attendance_status_id: nil) }

  private

  # No one gets more than the company's monthly O (planned off) limit.
  def off_days_within_monthly_limit
    limit = (company || user&.company)&.max_off_days_per_month.to_i
    return if limit.zero? || date.blank?

    taken = StaffAttendance.for_month(date)
      .where(user_id: user_id)
      .where.not(id: id)
      .joins(:attendance_status)
      .where(attendance_statuses: { code: AttendanceStatus::OFF_CODE })
      .count
    return if taken < limit

    errors.add(:base, :off_days_limit, message: I18n.t("accounting.attendance.off_days_limit", count: limit))
  end
end
