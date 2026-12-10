# frozen_string_literal: true

class CustomerInvoiceLine < ApplicationRecord
  include UnitReferenced
  include MoneyInputs
  include WholeSalesQuantity

  # Grouped under the invoice (its associated_audits) for the invoice timeline.
  # position only reorders rows, so it is not worth a timeline entry.
  audited associated_with: :customer_invoice, except: %i[position]

  belongs_to :customer_invoice
  # Set on the product lines of a bundle; Sales::BundleLines owns their
  # quantity and price, so the price callbacks below leave them alone.
  belongs_to :customer_invoice_bundle, optional: true, inverse_of: :customer_invoice_lines
  # Set on a bundle line that fills an "any version" item: the family it was picked from.
  belongs_to :bundle_family, class_name: "ProductFamily", optional: true
  belongs_to :ingredient
  references_unit :unit, column: :unit_id

  monetize :unit_price_cents
  monetize :line_total_cents
  money_input :unit_price_cents

  validates :quantity, numericality: { greater_than: 0 }
  validates :unit_price_cents, numericality: { greater_than_or_equal_to: 0 }
  validate :unit_valid_for_ingredient

  before_validation :apply_product_selling_price
  before_validation :record_list_price
  before_validation :derive_line_total

  scope :ordered, -> { order(:position, :created_at) }
  scope :unbundled, -> { where(customer_invoice_bundle_id: nil) }

  # What the customer actually paid for this line: its total less its share of
  # the invoice discount (bundle lines already carry their bundle share).
  def net_line_total_cents = line_total_cents.to_i - discount_share_cents.to_i

  # Paid price per unit, in the line's own unit.
  def net_unit_price_cents
    quantity.to_d.positive? ? (net_line_total_cents / quantity.to_d).round : 0
  end

  def bundled?
    customer_invoice_bundle_id.present? || association(:customer_invoice_bundle).target.present?
  end

  # Quantity sold, converted to the ingredient's base stock unit (the unit stock
  # and costing are kept in). Falls back to the raw quantity for legacy units.
  def base_quantity
    return quantity.to_d if ingredient.blank?

    ingredient.to_base(quantity, unit)
  rescue ArgumentError
    quantity.to_d
  end

  private

  def sales_document = customer_invoice

  # A price nobody set falls back to the product's selling price — the same
  # starting value the form fills on product select. "Nobody set" means a
  # blank field (nil) or the column's default 0 on a line built in code
  # without a price. A 0 someone typed is a real price (a free item) and is
  # kept; record_list_price marks it as changed.
  def apply_product_selling_price
    return if ingredient.blank? || bundled?
    return unless price_unset?

    self.unit_price_cents = ingredient.selling_price_cents.to_i
  end

  def price_unset?
    return true if unit_price_cents.nil?

    new_record? && unit_price_cents.zero? && !unit_price_cents_came_from_user?
  end

  # The auto-filled price is captured when the line is created or its product
  # changes. Lines from before this existed keep a NULL list price and are
  # never flagged, so old and imported invoices don't suddenly read as edited.
  def record_list_price
    return if ingredient.blank? || bundled?
    # Imported history carries the old system's prices; nothing was overridden here.
    return if customer_invoice&.historical?

    self.list_price_cents = ingredient.selling_price_cents.to_i if new_record? || ingredient_id_changed?
    self.price_overridden = list_price_cents.present? && unit_price_cents.to_i != list_price_cents
  end

  # Unit price (firm, after any tier/override discount the seller applied) is the
  # source of truth; the line total follows from it.
  def derive_line_total
    return if bundled? # Sales::BundleLines set the exact share

    self.line_total_cents = (quantity.to_d * unit_price_cents.to_i).round
  end

  def unit_valid_for_ingredient
    return if unit.blank? || ingredient.blank?
    return if ingredient.available_units.include?(unit)

    errors.add(:unit, :invalid)
  end
end
