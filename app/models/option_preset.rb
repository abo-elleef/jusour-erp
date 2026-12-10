# frozen_string_literal: true

# A value list a company saves to reuse when it sets up a family's option —
# e.g. its usual shade range, or S/M/L/XL. The company creates them; none are
# seeded.
class OptionPreset < ApplicationRecord
  include Tenantable

  audited associated_with: :company, except: %i[company_id]

  validates :name, presence: true, length: { maximum: 60 },
    uniqueness: { scope: :company_id, case_sensitive: false }
  validate :has_values

  before_validation :tidy_values

  scope :ordered, -> { order(Arel.sql("lower(option_presets.name)")) }

  # Form field: one value per line, or separated by commas.
  def values_text
    values.join("\n")
  end

  def values_text=(text)
    self.values = self.class.split_values(text)
  end

  def self.split_values(text)
    text.to_s.split(/[\n,،]/).map(&:squish).compact_blank.uniq(&:downcase)
  end

  private

  def tidy_values
    self.values = Array(values).map { |v| v.to_s.squish }.compact_blank.uniq(&:downcase)
  end

  def has_values
    errors.add(:values, :blank) if values.blank?
  end
end
