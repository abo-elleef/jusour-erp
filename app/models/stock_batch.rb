# frozen_string_literal: true

class StockBatch < ApplicationRecord
  EXPIRING_SOON_DAYS = 2

  belongs_to :ingredient
  belongs_to :location, optional: true
  belongs_to :supplier, optional: true
  belongs_to :vendor_invoice_line, optional: true
  has_many :stock_adjustments, dependent: :nullify

  # Price corrections only (the batch price check, landed cost): who moved a
  # batch's unit price, when, from what. Quantities move on every sale and are
  # recorded as stock movements instead.
  audited only: :cost_per_unit_cents, on: [:update], associated_with: :ingredient

  scope :fifo_order, -> { order(received_on: :asc, created_at: :asc) }
  scope :with_stock, -> { where("quantity_remaining > 0") }
  # Still good today but past its date within +days+. Batches already past
  # their date are +expired+ instead: "use it soon" and "write it off" are
  # different jobs, and mixing them buried the few real ones.
  scope :expiring_soon, lambda { |days = EXPIRING_SOON_DAYS|
    where(expires_on: Date.current..(Date.current + days.days))
      .where("quantity_remaining > 0")
  }
  scope :expired, lambda {
    where("expires_on < ?", Date.current).where("quantity_remaining > 0")
  }

  def expired?
    expires_on.present? && expires_on < Date.current
  end
end
