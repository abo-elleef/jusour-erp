# frozen_string_literal: true

# A bundle coming back on a credit note, N times. Bundles come back whole only
# (the user's rule): its products are normal CreditNoteLines pointing back
# here, which Sales::CreditNoteBundleLines builds from the invoice bundle, at
# what the customer actually paid for it (bundle price share and invoice
# discount included). The lines are never taken from a form.
class CreditNoteBundle < ApplicationRecord
  belongs_to :credit_note, inverse_of: :credit_note_bundles
  belongs_to :customer_invoice_bundle
  # The credit note saves these; autosave: false stops this side saving them
  # first, before they have their credit note key (same as CustomerInvoiceBundle).
  has_many :credit_note_lines, -> { order(:position, :created_at) },
    inverse_of: :credit_note_bundle, autosave: false

  validates :quantity, numericality: { only_integer: true, greater_than: 0,
                                       less_than_or_equal_to: CustomerInvoiceBundle::MAX_QUANTITY }

  validate :variant_picks_returnable

  before_validation { self.name = customer_invoice_bundle&.name if customer_invoice_bundle }
  before_save { self.credit_note_id ||= credit_note&.id }

  # Which versions of an "any version" item came back, picked by the rep:
  # { family_id => { "per" => units per bundle, "picks" => { ingredient_id => units } } }.
  # The form posts only the picks, as JSON { family_id => { ingredient_id => units } }.
  def variant_picks_json=(json)
    parsed = json.is_a?(Hash) ? json : (JSON.parse(json.to_s.presence || "{}") rescue {})
    @posted_picks = parsed.is_a?(Hash) ? parsed.transform_keys(&:to_s) : {}
  end

  def variant_picks_json
    variant_picks.to_h { |family_id, entry| [family_id, entry["picks"] || {}] }.to_json
  end

  # Public: run by Sales::CreditNoteBundleLines before the lines are built.
  # Takes the families and units per bundle from the invoice bundle, and the
  # picks from the form when it sent any.
  def prepare_variant_picks
    sold = customer_invoice_bundle&.variant_picks || {}
    self.variant_picks = sold.to_h do |family_id, entry|
      posted = @posted_picks ? @posted_picks[family_id] : variant_picks.dig(family_id, "picks")
      picks = (posted || {}).to_h.transform_keys(&:to_s)
        .transform_values { |units| units.to_s.to_i }.select { |_, units| units.positive? }
      [family_id, { "per" => entry["per"].to_i, "picks" => picks }]
    end
  end

  def required_units(family_id)
    variant_picks.dig(family_id.to_s, "per").to_i * quantity.to_i
  end

  def picked_units(family_id)
    (variant_picks.dig(family_id.to_s, "picks") || {}).values.sum(&:to_i)
  end

  # { ingredient_id => units } still returnable of one family on the invoice
  # bundle: picked when sold, less what other (not void) credit notes took back.
  def returnable_variants(family_id)
    sold = (customer_invoice_bundle&.variant_picks&.dig(family_id.to_s, "picks") || {}).transform_values(&:to_i)
    others = self.class.where(customer_invoice_bundle_id: customer_invoice_bundle_id)
      .where.not(id: id).joins(:credit_note).where.not(credit_notes: { status: "void" })
    others = others.where.not(credit_note_id: credit_note_id) if credit_note_id
    others.each do |other|
      (other.variant_picks.dig(family_id.to_s, "picks") || {}).each { |ingredient_id, units| sold[ingredient_id] = sold[ingredient_id].to_i - units.to_i }
    end
    sold.select { |_, units| units.positive? }
  end

  private

  def variant_picks_returnable
    return if marked_for_destruction? || variant_picks.blank?

    families = ProductFamily.where(id: variant_picks.keys).index_by { |f| f.id.to_s }
    variant_picks.each do |family_id, entry|
      family_name = families[family_id]&.name
      left = returnable_variants(family_id)
      over = (entry["picks"] || {}).find { |ingredient_id, units| units.to_i > left[ingredient_id].to_i }
      if over
        errors.add(:base, :variant_over_returnable, bundle: name, product: Ingredient.find_by(id: over.first)&.name)
      elsif picked_units(family_id) != required_units(family_id)
        errors.add(:base, :variant_picks_incomplete, bundle: name, family: family_name,
                   required: required_units(family_id), picked: picked_units(family_id))
      end
    end
  end
end
