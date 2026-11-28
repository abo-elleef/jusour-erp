# frozen_string_literal: true

# One staff member retired: their work handed to a successor in one go
# (Staff::Retirement). `handed_over` keeps how many of each kind moved, keyed
# by the handover's key (Staff::Handovers::*), so the record still reads right
# after more kinds are added.
class StaffRetirement < ApplicationRecord
  include Tenantable

  belongs_to :user
  belongs_to :successor, class_name: "User"
  belongs_to :retired_by, class_name: "User"

  validates :retired_on, presence: true

  scope :recent, -> { order(created_at: :desc) }

  def handed_over_total
    handed_over.values.sum(&:to_i)
  end
end
