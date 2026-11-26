# frozen_string_literal: true

class VendorInvoiceLine < ApplicationRecord
  include UnitReferenced

  belongs_to :vendor_invoice
  belongs_to :ingredient
  references_unit :unit, column: :unit_id
  has_one :stock_batch, dependent: :nullify

  monetize :unit_price_cents
  monetize :line_total_cents

  # A draft is a half-typed document — a line may name an ingredient before its
  # quantity is known. Posting re-arms the strict check, so an incomplete line
  # cannot slip into a received invoice.
  validates :quantity, numericality: { greater_than: 0 }, unless: :draft_parent?
  validates :quantity, numericality: { greater_than_or_equal_to: 0 }, if: :draft_parent?

  before_validation :default_blank_quantity

  # The column is NOT NULL, and a draft line may name an ingredient before the
  # quantity is known. Zero still fails the strict `greater_than: 0` check once the
  # invoice leaves draft, so an unfilled line cannot slip into a received invoice.
  def default_blank_quantity
    self.quantity = 0 if quantity.blank?
  end

  def draft_parent?
    vendor_invoice&.draft?
  end

  def awaiting_quantity?
    quantity.to_d <= 0
  end
  validates :line_total_cents, numericality: { greater_than_or_equal_to: 0 }
  validates :position, numericality: { only_integer: true, greater_than_or_equal_to: 0 }

  before_validation :derive_unit_price

  scope :ordered, -> { order(:position, :created_at) }

  # Quantity entered in `unit` (may be an alternate purchase unit) converted to
  # the ingredient's base unit — the unit all stock/costing is stored in.
  def base_quantity
    return quantity.to_d if ingredient.blank?

    ingredient.to_base(quantity, unit)
  rescue ArgumentError
    # Legacy/orphaned unit — e.g. the ingredient's base unit was later changed,
    # which drops its alternate units, leaving this line's stored unit unknown.
    # Treat the recorded quantity as base so the invoice still renders.
    quantity.to_d
  end

  # Cost per BASE unit — line total is the source of truth, so this never loses money.
  def base_unit_price_cents
    base = base_quantity
    base.nonzero? ? Inventory::UnitCost.round(line_total_cents.to_d / base) : 0
  end

  private

  def derive_unit_price
    self.unit_price_cents = quantity.to_d.zero? ? 0 : (line_total_cents.to_d / quantity.to_d).round
  end
end
