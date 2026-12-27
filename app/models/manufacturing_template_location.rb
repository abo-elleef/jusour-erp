# frozen_string_literal: true

# How one location uses a manufacturing template:
#
#   manual    staff record each run (the same as having no row)
#   automatic the system records the run from what the branch used that day
#             (Inventory::AutomaticManufacturingService); staff cannot
#   not_made  not cooked there: the production sheet leaves it out
class ManufacturingTemplateLocation < ApplicationRecord
  MODES = %w[manual automatic not_made].freeze

  # Shown on the template page (ManufacturingTemplate#own_and_associated_audits).
  audited associated_with: :manufacturing_template, except: %i[manufacturing_template_id automatic_since]

  belongs_to :manufacturing_template, inverse_of: :manufacturing_template_locations
  belongs_to :location

  validates :mode, inclusion: { in: MODES }
  validates :location_id, uniqueness: { scope: :manufacturing_template_id }
  validate :same_company_location

  scope :automatic, -> { where(mode: "automatic") }

  before_save :stamp_automatic_since, if: -> { new_record? || will_save_change_to_mode? }

  # A kitchen's stock leaves by transfer, not by sale, so only branches cook
  # by what they sold.
  def self.modes_for(location)
    location.branch? ? MODES : MODES - %w[automatic]
  end

  def automatic?
    mode == "automatic"
  end

  def not_made?
    mode == "not_made"
  end

  private

  def same_company_location
    return if location.nil? || manufacturing_template.nil?

    errors.add(:location, :invalid) if location.company_id != manufacturing_template.company_id
    errors.add(:mode, :branches_only) if automatic? && !location.branch?
  end

  # Days before the switch were recorded by hand, or missed: never cooked now.
  def stamp_automatic_since
    self.automatic_since = automatic? ? BusinessDay.current_date(location: location) : nil
  end
end
