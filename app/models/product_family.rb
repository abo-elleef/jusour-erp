# frozen_string_literal: true

# One product sold in several versions — a composite in shades, gloves in
# sizes, burs by grit and size. Each version (variant) is a normal Ingredient
# with its own stock, batches, price and history; the family only groups them
# and says what varies (ProductOption) and how (ProductOptionValue).
#
# Nothing about the vertical is built in: a company names its own options.
class ProductFamily < ApplicationRecord
  include Tenantable

  # How pickers tell a family apart from a product id: "family:<id>".
  OPTION_PREFIX = "family:"

  audited associated_with: :company, except: %i[company_id]
  has_associated_audits

  belongs_to :ingredient_category, optional: true
  has_many :product_options, -> { order(:position, :created_at) }, dependent: :destroy, inverse_of: :product_family
  has_many :product_option_values, through: :product_options
  # Deleting a family leaves its products as ordinary products.
  has_many :variants, class_name: "Ingredient", dependent: :nullify, inverse_of: :product_family
  # Bundles sell "any version" of the family: keep those bundles whole.
  has_many :bundle_items, dependent: :restrict_with_error

  validates :name, presence: true, length: { maximum: 120 },
    uniqueness: { scope: :company_id, case_sensitive: false }
  validate :category_belongs_to_company

  before_destroy :clear_variant_values, prepend: true

  scope :active, -> { where(active: true) }
  scope :ordered, -> { order(Arel.sql("lower(product_families.name)")) }

  def self.ransackable_attributes(_auth_object = nil)
    %w[name active ingredient_category_id created_at]
  end

  def self.ransackable_associations(_auth_object = nil)
    %w[ingredient_category]
  end

  # The versions that can be sold: active products of this family.
  def sellable_variants
    variants.where(active: true)
  end

  # The family's usual selling price, for a bundle's "any version" item: the
  # price most of its active versions have (the higher one on a tie).
  def reference_price_cents
    prices = sellable_variants.pluck(:selling_price_cents).map(&:to_i)
    return 0 if prices.empty?

    prices.tally.max_by { |price, count| [count, price] }.first
  end

  # Every combination of option values, in option order, as arrays of
  # ProductOptionValue. Options without values are skipped.
  def all_combinations
    lists = product_options.map { |o| o.product_option_values.to_a }.reject(&:empty?)
    return [] if lists.empty?

    lists.first.product(*lists.drop(1))
  end

  # Value-id keys ("id|id") of the combinations some variant already has.
  def taken_combination_keys
    variants.includes(:ingredient_option_values).map(&:variant_combination_key).to_set
  end

  # Combinations no variant has yet — what "Add variants" offers.
  def missing_combinations
    taken = taken_combination_keys
    all_combinations.reject { |combo| taken.include?(self.class.combination_key(combo.map(&:id))) }
  end

  def self.combination_key(value_ids)
    value_ids.compact.map(&:to_s).sort.join("|")
  end

  # The variant a new one is copied from: units, category, price, stock levels.
  def template_variant
    variants.includes(:ingredient_units, :ingredient_location_accesses).order(:created_at).first
  end

  # Suggested name of a new variant: "Parion A2", "Teka Round blue 016".
  def variant_name_for(values)
    [name, *values.map(&:name)].join(" ").squish
  end

  private

  def category_belongs_to_company
    return if ingredient_category.nil? || ingredient_category.company_id == company_id

    errors.add(:ingredient_category, :invalid)
  end

  def clear_variant_values
    IngredientOptionValue.where(ingredient_id: variants.select(:id)).delete_all
  end
end
