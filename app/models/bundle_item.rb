# frozen_string_literal: true

# One product in a Bundle, in the product's own (default) unit — the unit its
# selling price is quoted in, so the bundle's list price adds up directly.
#
# Or "any version of a product family" (product_family set instead of
# ingredient): e.g. 4 composites, any shade. The versions are picked where the
# bundle is sold (CustomerInvoiceBundle#variant_picks), returned
# (CreditNoteBundle#variant_picks) or ordered on the website.
class BundleItem < ApplicationRecord
  audited associated_with: :bundle

  belongs_to :bundle, inverse_of: :bundle_items
  belongs_to :ingredient, optional: true
  belongs_to :product_family, optional: true

  validates :quantity, numericality: { only_integer: true, greater_than: 0, less_than_or_equal_to: 9_999 }
  validate :one_target

  def family_item?
    product_family_id.present?
  end

  # The form posts both kinds through one picker: a product id, or
  # "family:<id>" (ProductFamily::OPTION_PREFIX) for any version.
  def target=(value)
    value = value.to_s
    if value.start_with?(ProductFamily::OPTION_PREFIX)
      self.product_family_id = value.delete_prefix(ProductFamily::OPTION_PREFIX)
      self.ingredient_id = nil
    else
      self.ingredient_id = value.presence
      self.product_family_id = nil
    end
  end

  def target
    family_item? ? "#{ProductFamily::OPTION_PREFIX}#{product_family_id}" : ingredient_id
  end

  def display_name
    return ingredient&.name.to_s unless family_item?

    I18n.t("sales.bundles.any_variant", name: product_family&.name.to_s)
  end

  # One unit's selling price: the product's, or for a family item its usual
  # price (see ProductFamily#reference_price_cents).
  def unit_list_price_cents
    family_item? ? product_family&.reference_price_cents.to_i : ingredient&.selling_price_cents.to_i
  end

  def unit
    family_item? ? product_family&.template_variant&.unit : ingredient&.unit
  end

  private

  def one_target
    errors.add(:base, :blank_target) if ingredient_id.blank? == product_family_id.blank?
  end
end
