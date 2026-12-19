# frozen_string_literal: true

# A measurement unit available to a company. A default set is seeded on company
# creation (marked `system` as provenance only); companies can add their own on
# top. Built-in and custom units are otherwise identical — both can be renamed
# or deleted (deletion is blocked only while the unit is referenced).
class Unit < ApplicationRecord
  include Tenantable

  # Built-in units seeded for every company.
  DEFAULTS = %w[kg g lbs oz liters ml pieces packs gallons bales].freeze

  validates :name, presence: true, uniqueness: { scope: :company_id, case_sensitive: false }

  scope :active, -> { where(active: true) }
  scope :ordered, -> { order(:position, :name) }

  # Ingredients that use this unit as their base unit or as an alternate unit.
  def ingredients_using
    scoped = Ingredient.unscoped_by_company.where(company_id: company_id)
    alt_ids = IngredientUnit.unscoped_by_company.where(company_id: company_id, unit_id: id).select(:ingredient_id)
    scoped.where(unit_id: id).or(scoped.where(id: alt_ids))
  end

  # True when any record still points at this unit (a foreign key would
  # otherwise block deletion).
  def in_use?
    ::Inventory::UnitUsage.referenced?(self)
  end

  # Any unit that isn't referenced anywhere can be deleted (built-in and custom
  # units are treated identically — `system` is seed provenance only).
  def deletable?
    !in_use?
  end

  # Seed the built-in units for a company (idempotent).
  def self.seed_defaults!(company)
    DEFAULTS.each_with_index do |name, i|
      company.units.where("LOWER(name) = ?", name).first ||
        company.units.create!(name: name, system: true, active: true, position: i)
    end
  end
end
