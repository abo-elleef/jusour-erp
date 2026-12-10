# frozen_string_literal: true

# What varies inside a ProductFamily, named by the company: "Shade", "Size",
# "Grit". Its choices are ProductOptionValue rows.
class ProductOption < ApplicationRecord
  audited associated_with: :product_family

  belongs_to :product_family, inverse_of: :product_options
  has_many :product_option_values, -> { order(:position, :created_at) }, dependent: :destroy,
    inverse_of: :product_option
  # An option a variant still uses cannot be removed.
  has_many :ingredient_option_values, dependent: :restrict_with_error

  validates :name, presence: true, length: { maximum: 60 },
    uniqueness: { scope: :product_family_id, case_sensitive: false }

  before_create :place_last

  # Adds the names that are not there yet, in the order given; returns the new rows.
  def add_values!(names)
    existing = product_option_values.map { |v| v.name.downcase }
    next_position = (product_option_values.map(&:position).max || -1) + 1
    names.map(&:to_s).map(&:squish).compact_blank.uniq(&:downcase).filter_map do |name|
      next if existing.include?(name.downcase)

      existing << name.downcase
      value = product_option_values.create!(name: name, position: next_position)
      next_position += 1
      value
    end
  end

  private

  def place_last
    return unless position.to_i.zero?

    self.position = (ProductOption.where(product_family_id: product_family_id).maximum(:position) || -1) + 1
  end
end
