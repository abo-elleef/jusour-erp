# frozen_string_literal: true

class CreditNoteLine < ApplicationRecord
  include UnitReferenced
  include MoneyInputs
  include WholeSalesQuantity

  belongs_to :credit_note
  belongs_to :ingredient
  # Set on the lines of a returned bundle (see Sales::CreditNoteBundleLines).
  belongs_to :credit_note_bundle, optional: true, inverse_of: :credit_note_lines
  references_unit :unit, column: :unit_id

  monetize :unit_price_cents
  monetize :line_total_cents
  money_input :unit_price_cents

  validates :quantity, numericality: { greater_than: 0 }
  validates :unit_price_cents, numericality: { greater_than_or_equal_to: 0 }

  before_validation :derive_line_total

  scope :ordered, -> { order(:position, :created_at) }

  def bundled?
    credit_note_bundle_id.present? || association(:credit_note_bundle).target.present?
  end

  # Returned quantity in the ingredient's base stock unit.
  def base_quantity
    return quantity.to_d if ingredient.blank?

    ingredient.to_base(quantity, unit)
  rescue ArgumentError
    quantity.to_d
  end

  private

  def sales_document = credit_note

  # A bundle line's total is its exact share of what was paid, set by
  # Sales::CreditNoteBundleLines; its unit price is only that ÷ quantity.
  def derive_line_total
    return if bundled?

    self.line_total_cents = (quantity.to_d * unit_price_cents.to_i).round
  end
end
