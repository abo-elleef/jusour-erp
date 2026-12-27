# frozen_string_literal: true

# Stores a user-confirmed inventory value (in cents) for a given date and company.
# Used by the P&L to supply opening and closing stock values for the trading account.
class InventorySnapshot < ApplicationRecord
  include Tenantable

  monetize :value_cents

  validates :snapshot_date, presence: true
  validates :value_cents, numericality: { greater_than_or_equal_to: 0 }
  validates :snapshot_date, uniqueness: { scope: :company_id }

  scope :on_or_before, ->(date) { where(snapshot_date: ..date).order(snapshot_date: :desc) }

  # The counts a period opens and closes with. With no count taken inside the
  # period both are the same one, and stock reads as unchanged: dropping either
  # end would turn the whole stock into profit or loss.
  def self.for_period(start_date, end_date, company: Current.company)
    counts = where(company: company)
    [counts.on_or_before(start_date).first, counts.on_or_before(end_date).first]
  end

  def self.find_or_build_for(date, company: Current.company)
    where(company_id: company.id, snapshot_date: date).first_or_initialize
  end
end
