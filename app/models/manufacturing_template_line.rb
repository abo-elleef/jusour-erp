# frozen_string_literal: true

class ManufacturingTemplateLine < ApplicationRecord
  include UnitReferenced

  # Shown on the template page (ManufacturingTemplate#own_and_associated_audits).
  audited associated_with: :manufacturing_template, except: %i[manufacturing_template_id]

  belongs_to :manufacturing_template
  belongs_to :ingredient
  references_unit :unit, column: :unit_id

  validates :quantity_used, numericality: { greater_than: 0 }
  validates :ingredient_id, uniqueness: { scope: :manufacturing_template_id }
  validate :ingredient_cannot_be_output
  validate :unit_valid_for_ingredient

  # quantity_used converted to the input ingredient's base unit.
  def base_quantity_used
    ingredient.to_base(quantity_used, unit)
  rescue ArgumentError
    # Legacy/orphaned unit — treat the stored quantity as base so template
    # show/cost pages still render instead of crashing.
    quantity_used.to_d
  end

  # The item's units changed after the line was saved, so it can't be saved
  # again until someone picks one of its units.
  def unit_unavailable?
    unit.present? && ingredient.present? && ingredient.available_units.exclude?(unit)
  end

  private

  def unit_valid_for_ingredient
    errors.add(:unit, :invalid) if unit_unavailable?
  end

  def ingredient_cannot_be_output
    return if manufacturing_template.blank? || ingredient_id.blank?
    return unless ingredient_id == manufacturing_template.output_ingredient_id

    errors.add(:ingredient_id, :cannot_be_output)
  end
end
