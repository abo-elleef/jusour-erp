# frozen_string_literal: true

# One visit to a branch's public menu: a visitor's activity with no gap longer
# than IDLE_LIMIT. Written only by MenuVisits::Recorder.
#
# A visitor is one browser (a random id in a cookie, see
# Public::MenuVisitsController), not a person: the same customer on two phones is
# two visitors until they order from both with one phone number, which is how
# Accounting::MenuFunnelReportService joins them.
class MenuVisit < ApplicationRecord
  include Tenantable

  IDLE_LIMIT = 30.minutes

  # How far a visit got, in order. Reaching a step counts as passing the ones
  # before it (someone back with a full basket goes straight to checkout).
  # Accepted is not here: it is read from the visit's order requests, since a
  # cashier decides it later.
  STEPS = %w[menu item basket checkout sent].freeze
  SOURCES = %w[facebook instagram whatsapp tiktok google qr app other direct].freeze

  belongs_to :location
  has_many :online_order_requests, dependent: :nullify

  validates :visitor_id, :business_date, :started_at, :last_seen_at, presence: true
  validates :source, inclusion: { in: SOURCES }
  validates :furthest_step, inclusion: { in: 0...STEPS.size }
end
