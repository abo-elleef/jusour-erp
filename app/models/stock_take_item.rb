# frozen_string_literal: true

class StockTakeItem < ApplicationRecord
  include UnitReferenced

  belongs_to :stock_take
  belongs_to :ingredient
  references_unit :counted_unit, column: :counted_unit_id

  # Why the shelf differs from the system. Required before a take with this
  # line can be applied (StockTake#lines_missing_reason), only when the count
  # differs; "unknown" is a real choice so nobody skips it silently.
  REASONS = %w[miscount waste_not_logged damaged_expired theft_missing recipe_short unknown].freeze

  validates :reason, inclusion: { in: REASONS }, allow_blank: true
  validates :note, length: { maximum: 500 }

  # A count this many times the system balance is far more often a number
  # typed in one unit and saved in a bigger one (2500 grams saved as 2500
  # "10 kg tubs" = 25 tonnes) than a real find, so it must be confirmed before
  # it moves stock. The count_check Stimulus controller uses the same factor.
  LARGE_COUNT_FACTOR = 5

  # +base_counted+ and +expected+ in the ingredient's base unit. Only judged
  # when the system has stock: with none there is nothing to compare with.
  def self.large_count?(base_counted, expected)
    expected = expected.to_d
    expected.positive? && base_counted.to_d > expected * LARGE_COUNT_FACTOR
  end

  def large_count?
    counted_quantity.present? && self.class.large_count?(base_counted_quantity, expected_quantity)
  end

  def counted?
    counted_quantity.present?
  end

  # The unit a line is counted in: what was saved with the count, else the
  # ingredient's count unit (the main unit when it has none). A line not counted
  # yet ignores its stored unit — saving the sheet stores one on every line.
  def entry_unit
    (counted_unit.presence if counted?) || ingredient.default_count_unit
  end

  def differs?
    variance.present? && !variance.to_d.zero?
  end

  def needs_reason?
    differs? && reason.blank?
  end

  def reason_label
    reason.present? ? I18n.t("inventory.stock_takes.reasons.#{reason}") : nil
  end

  # Counted quantity converted to the ingredient's base unit (counted_unit may
  # be an alternate). Expected quantity is already stored in the base unit.
  def base_counted_quantity
    ingredient.to_base(counted_quantity.to_d, counted_unit)
  rescue ArgumentError
    # Unknown/legacy counted unit — treat the typed count as base so show pages
    # and variance display still render.
    counted_quantity.to_d
  end

  # A blank count means "not counted" — leave variance nil so completion skips
  # the item and its balance stays untouched (rather than treating blank as a
  # physical count of zero, which would wipe the ingredient's stock).
  def calculate_variance!
    self.variance = counted_quantity.blank? ? nil : (base_counted_quantity - expected_quantity.to_d)
  end

  # Location WAC (or fallback). Pass +location_cost+ from a preloaded map to avoid N+1.
  def unit_cost_cents(location_cost: nil)
    return location_cost.to_d unless location_cost.nil?

    Inventory::LocationUnitCost.call(ingredient: ingredient, location: stock_take.location)
  end

  def counted_value_cents(location_cost: nil)
    return nil if counted_quantity.blank?

    (base_counted_quantity * unit_cost_cents(location_cost: location_cost)).round
  end

  def expected_value_cents(location_cost: nil)
    (expected_quantity.to_d * unit_cost_cents(location_cost: location_cost)).round
  end

  def variance_value_cents(location_cost: nil)
    return nil if variance.blank?

    (variance.to_d * unit_cost_cents(location_cost: location_cost)).round
  end
end
