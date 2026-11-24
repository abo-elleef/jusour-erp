# frozen_string_literal: true

class PrintLog < ApplicationRecord
  PRINT_TYPES = %w[receipt kitchen bar expo pick_station station drawer_close].freeze
  # handled: a failed ticket the cashier dealt with by hand (read out, written down).
  # It clears the failure without printing a second copy.
  STATUSES = %w[pending sent failed skipped handled].freeze

  # A job is either an order's ticket or a drawer's closing slip.
  belongs_to :order, optional: true
  belongs_to :cash_drawer_session, optional: true
  # The register that should print it. Only set for drawer slips — an order's receipt
  # takes its register from the order itself.
  belongs_to :workstation, optional: true
  belongs_to :printer, optional: true

  validates :print_type, inclusion: { in: PRINT_TYPES }
  validates :status, inclusion: { in: STATUSES }
  validate :belongs_to_one_subject

  def subject
    order || cash_drawer_session
  end

  def company_id
    subject&.company_id
  end

  # How long a register's claim holds. Long enough to cover a print and its retries,
  # short enough that a register which claimed and then died doesn't strand the job.
  CLAIM_TTL = 2.minutes

  # A register that just claimed a job may fetch it again only as an immediate retry
  # of a fetch that failed on the network (nothing printed). Long enough for the
  # browser's three spaced attempts, far shorter than the next sweep cycle matters.
  CLAIM_RETRY_WINDOW = 30.seconds

  # Jobs nobody is currently printing — what a page asks for when it recovers.
  # A job a register already holds is NOT offered back to that same register: it has
  # the bytes and has very likely printed them. Offering it back is how a tab whose
  # confirmation kept bouncing (expired security token) reprinted the same kitchen
  # ticket every few seconds (SAQR, 2026-11-24).
  scope :unclaimed, -> { where("print_logs.claimed_at IS NULL OR print_logs.claimed_at < ?", CLAIM_TTL.ago) }

  # Failed jobs nobody has since printed successfully (same order, ticket type and
  # printer) — what the cashier still needs to act on.
  FAILED_WINDOW = 12.hours
  scope :needs_attention, lambda {
    where(status: "failed").where("print_logs.updated_at > ?", FAILED_WINDOW.ago).unresolved
  }

  # No later successful print of the same ticket (same order or drawer, ticket type
  # and printer). A failed job that is not unresolved was reprinted afterwards.
  scope :unresolved, lambda {
    where(
      "NOT EXISTS (SELECT 1 FROM print_logs later WHERE later.status = 'sent' " \
      "AND later.print_type = print_logs.print_type " \
      "AND later.order_id IS NOT DISTINCT FROM print_logs.order_id " \
      "AND later.cash_drawer_session_id IS NOT DISTINCT FROM print_logs.cash_drawer_session_id " \
      "AND later.printer_id IS NOT DISTINCT FROM print_logs.printer_id " \
      "AND later.created_at > print_logs.created_at)"
    )
  }

  # The raw error says what broke in technical terms ("Failed to fetch", "Connection
  # timed out after 5000ms"). This says it in words a cashier can act on.
  FAILURE_REASONS = [
    [/failed to fetch|networkerror|load failed/i, :agent_unreachable],
    [/timed? ?out|etimedout/i, :printer_timeout],
    [/refused|econnrefused/i, :printer_refused],
    [/ehostunreach|enetunreach|no route|unreachable/i, :printer_unreachable],
    [/usb_printer_missing_device_name/, :usb_device_missing],
    [/no_active_|no printer/i, :no_printer]
  ].freeze

  def failure_reason_key
    message = error_message.to_s
    FAILURE_REASONS.each { |pattern, key| return key if message.match?(pattern) }
    return :no_printer if printer_id.nil?

    :unknown
  end

  # The Turbo stream the job is announced on. Receipts for a named register go to
  # that register only; everything else is shared across the branch.
  def stream_name
    company = company_id
    location = order&.location_id || cash_drawer_session&.location_id
    register = addressed_register_id
    return "pos_prints_#{company}" if location.blank?

    register.present? ? "pos_prints_#{company}_#{location}_#{register}" : "pos_prints_#{company}_#{location}"
  end

  # A shared job (kitchen, bar, expo tickets, a drawer slip that names no register)
  # is announced to every register at the branch and any one of them may print it.
  # A register whose print agent is down must leave these to the others.
  def shared?
    addressed_register_id.blank?
  end

  # Put a failed job back in the queue and tell the registers. The bytes are rebuilt
  # when a register fetches it, so a job that failed while building is retried with
  # the current code and data.
  def requeue!
    return false unless status == "failed"

    update!(status: "pending", error_message: nil, claimed_at: nil, claimed_by: nil)
    Turbo::StreamsChannel.broadcast_append_to(
      stream_name,
      target: "client-print-queue",
      partial: "pos/client_prints/job",
      locals: { print_log: self, order: order }.compact
    )
    true
  end

  # Atomically take this job for `client`. True for the first caller; false for
  # everyone else, and for a job already finished. One UPDATE decides it, so two
  # registers can never both win.
  #
  # The holder gets it again only with `refetch: true` and only within
  # CLAIM_RETRY_WINDOW: that is the browser retrying a fetch that never reached it.
  # Any other second ask from the holder means it already had the bytes, so handing
  # them out again would print a second copy.
  def self.claim!(id, client, refetch: false)
    scope = where(id: id, status: "pending")
    scope = if refetch
              scope.where("claimed_at IS NULL OR claimed_at < :ttl OR (claimed_by = :client AND claimed_at > :since)",
                          ttl: CLAIM_TTL.ago, client: client.to_s, since: CLAIM_RETRY_WINDOW.ago)
            else
              scope.where("claimed_at IS NULL OR claimed_at < :ttl", ttl: CLAIM_TTL.ago)
            end
    scope.update_all(claimed_at: Time.current, claimed_by: client.to_s) == 1
  end

  private

  def addressed_register_id
    case print_type
    when "receipt" then order&.workstation_id
    when "drawer_close" then workstation_id
    end
  end

  def belongs_to_one_subject
    return if order_id.present? ^ cash_drawer_session_id.present?

    errors.add(:base, "a print job belongs to an order or to a cash drawer session, not both or neither")
  end
end
