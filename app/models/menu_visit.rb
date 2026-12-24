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

  # The checkout's fields, by input name (MenuVisits::CheckoutRecorder).
  CHECKOUT_FIELDS = %w[fulfillment customer_name phone delivery_area_id address note payment_method payment_proof_image].freeze
  # The item popup asking for a required choice.
  ITEM_REFUSAL = "missing_choice"
  # Refusals the page shows by itself, without asking the server.
  BROWSER_REFUSALS = [ITEM_REFUSAL, "missing_proof", "bad_proof", "too_large", "no_connection"].freeze
  # Those, and every code OnlineOrders::SubmitService can answer with.
  REFUSALS = (BROWSER_REFUSALS + %w[
    closed spam invalid_phone missing_name blocked too_many_pending too_many_today too_many_requests
    bad_fulfillment missing_area missing_address empty_cart bad_items bad_payment_method prepay_required
  ]).freeze

  belongs_to :location
  has_many :online_order_requests, dependent: :nullify

  validates :visitor_id, :business_date, :started_at, :last_seen_at, presence: true
  validates :source, inclusion: { in: SOURCES }
  validates :furthest_step, inclusion: { in: 0...STEPS.size }

  # The visit a browser is on now, if it was active within IDLE_LIMIT.
  scope :current_for, lambda { |location:, visitor_id:, now: Time.current|
    where(location: location, visitor_id: visitor_id).where(last_seen_at: (now - IDLE_LIMIT)..)
                                                     .order(last_seen_at: :desc).limit(1)
  }
end
