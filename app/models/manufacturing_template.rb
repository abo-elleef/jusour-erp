# frozen_string_literal: true

class ManufacturingTemplate < ApplicationRecord
  include Tenantable
  include UnitReferenced

  audited associated_with: :company, except: %i[company_id]
  # ManufacturingTemplateLine and ManufacturingTemplateLocation changes.
  has_associated_audits

  CONTROL_MODES = %w[runs main_ingredient].freeze

  belongs_to :output_ingredient, class_name: "Ingredient"
  belongs_to :main_ingredient, class_name: "Ingredient", optional: true
  references_unit :yield_unit, column: :yield_unit_id
  has_many :manufacturing_template_lines, dependent: :destroy
  has_many :input_ingredients, through: :manufacturing_template_lines, source: :ingredient
  has_many :manufacturing_runs, dependent: :restrict_with_error
  has_many :manufacturing_template_locations, dependent: :destroy, inverse_of: :manufacturing_template

  accepts_nested_attributes_for :manufacturing_template_lines,
    allow_destroy: true,
    reject_if: proc { |attrs| attrs["ingredient_id"].blank? }
  # Manual is what a location without a row already is, so none is created.
  accepts_nested_attributes_for :manufacturing_template_locations,
    reject_if: proc { |attrs| attrs["id"].blank? && attrs["mode"] == "manual" }

  validates :name, presence: true, uniqueness: { scope: :company_id }
  validates :yield_quantity, numericality: { greater_than: 0 }
  validates :control_mode, inclusion: { in: CONTROL_MODES }
  validate :must_have_input_lines, if: :active?
  validate :yield_unit_valid_for_output
  validate :main_ingredient_is_an_input_line, if: :main_ingredient_controlled?
  validate :only_automatic_source_of_output, if: :active?

  scope :active, -> { where(active: true) }
  scope :ordered, -> { order(:position, :name) }

  # A run's size is driven by the actual amount of one designated input ("main
  # ingredient") rather than by an explicit run count. The recipe lines still
  # hold the ratios; the entered main amount just derives the multiplier.
  def main_ingredient_controlled?
    control_mode == "main_ingredient"
  end

  # manual, automatic or not_made (ManufacturingTemplateLocation::MODES).
  def mode_at(location)
    manufacturing_template_locations.detect { |setting| setting.location_id == location&.id }&.mode || "manual"
  end

  # Whether staff may record this template at +location+ by hand.
  def recorded_by_hand_at?(location)
    mode_at(location) == "manual"
  end

  # One setting per location for the form, blank ones built as manual.
  def settings_for(locations)
    existing = manufacturing_template_locations.index_by(&:location_id)
    locations.map do |location|
      existing[location.id] || manufacturing_template_locations.build(location: location, mode: "manual")
    end
  end

  # The input line that corresponds to the main ingredient (the one metered
  # against real received stock). nil unless configured.
  def main_line
    return nil if main_ingredient_id.blank?

    manufacturing_template_lines.detect { |line| line.ingredient_id == main_ingredient_id }
  end

  # yield_quantity converted to the output ingredient's base unit.
  def base_yield_quantity
    output_ingredient.to_base(yield_quantity, yield_unit)
  rescue ArgumentError
    # Legacy/orphaned yield unit — treat the stored quantity as base so template
    # show/cost pages still render instead of crashing.
    yield_quantity.to_d
  end

  def self.ransackable_attributes(_auth_object = nil)
    %w[name active position]
  end

  # Deep-copy this template and its input lines into a new unsaved record with
  # a unique name. Always inactive, so the kitchen can't record production on a
  # copy before someone has reviewed it.
  def duplicate
    copy = self.class.new(
      company_id: company_id,
      name: next_duplicate_name,
      active: false,
      position: position,
      notes: notes,
      output_ingredient_id: output_ingredient_id,
      yield_quantity: yield_quantity,
      yield_unit_id: yield_unit_id,
      control_mode: control_mode,
      main_ingredient_id: main_ingredient_id
    )
    manufacturing_template_lines.order(:created_at).each do |line|
      copy.manufacturing_template_lines.build(
        ingredient_id: line.ingredient_id,
        quantity_used: line.quantity_used,
        unit_id: line.unit_id
      )
    end
    copy
  end

  private

  def next_duplicate_name
    base = I18n.t("inventory.manufacturing.templates.copy_name", name: name)
    candidate = base
    n = 2
    while self.class.where(company_id: company_id).exists?(name: candidate)
      candidate = "#{base} #{n}"
      n += 1
    end
    candidate
  end

  def must_have_input_lines
    return if manufacturing_template_lines.any?

    errors.add(:base, :needs_input_lines)
  end

  # Two automatic templates making the same item at one branch would leave no
  # way to tell which one cooked it.
  def only_automatic_source_of_output
    location_ids = manufacturing_template_locations.select(&:automatic?).map(&:location_id)
    return if location_ids.empty?

    clash = ManufacturingTemplateLocation.automatic
      .joins(:manufacturing_template)
      .where(location_id: location_ids,
             manufacturing_templates: { active: true, company_id: company_id, output_ingredient_id: output_ingredient_id })
      .where.not(manufacturing_template_id: id)
      .includes(:manufacturing_template, :location).first
    return if clash.nil?

    errors.add(:base, :automatic_twice, template: clash.manufacturing_template.name, location: clash.location.name)
  end

  # The main ingredient must be one of the recipe's own input lines — that's the
  # line whose per-batch quantity gives the ratio the entered amount scales against.
  def main_ingredient_is_an_input_line
    if main_ingredient_id.blank?
      errors.add(:main_ingredient_id, :blank)
    elsif manufacturing_template_lines.reject(&:marked_for_destruction?).none? { |line| line.ingredient_id == main_ingredient_id }
      errors.add(:main_ingredient_id, :not_an_input)
    end
  end

  def yield_unit_valid_for_output
    return if yield_unit.blank? || output_ingredient.blank?
    return if output_ingredient.available_units.include?(yield_unit)

    errors.add(:yield_unit, :invalid)
  end
end
