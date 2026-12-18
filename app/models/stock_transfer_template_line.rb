# frozen_string_literal: true

class StockTransferTemplateLine < ApplicationRecord
  include UnitReferenced

  belongs_to :stock_transfer_template, inverse_of: :stock_transfer_template_lines, touch: true
  belongs_to :ingredient
  references_unit :unit, column: :unit_id

  validates :default_quantity, numericality: { greater_than_or_equal_to: 0 }
  validates :position, numericality: { only_integer: true, greater_than_or_equal_to: 0 }
  validate :unit_valid_for_ingredient

  before_validation :assign_default_unit

  scope :ordered, -> { order(:position, :created_at) }

  # The item's units changed after the line was saved, so it can't be saved
  # again until someone picks one of its units.
  def unit_unavailable?
    unit.present? && ingredient.present? && ingredient.available_units.exclude?(unit)
  end

  private

  def assign_default_unit
    return if unit.present? || ingredient.blank?

    self.unit = ingredient.unit
  end

  def unit_valid_for_ingredient
    errors.add(:unit, :invalid) if unit_unavailable?
  end
end
