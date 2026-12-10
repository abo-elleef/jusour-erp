# frozen_string_literal: true

# One bundle as sold on one customer invoice, N times. Its products are normal
# CustomerInvoiceLines pointing back here; Sales::BundleLines keeps them in
# step (quantities, and the bundle price spread over them). The lines can't be
# edited one by one: only the bundle's quantity, or the whole bundle removed.
#
# Name and price are copied from the bundle when it is added, so a later
# change to the bundle never rewrites this invoice. Nobody can override the
# price here (Bazzar's rule) — unit_price_cents is never taken from a form.
class CustomerInvoiceBundle < ApplicationRecord
  MAX_QUANTITY = 9_999

  audited associated_with: :customer_invoice

  belongs_to :customer_invoice, inverse_of: :customer_invoice_bundles
  belongs_to :bundle
  # The invoice saves these (they belong to it too); autosave: false stops this
  # side saving them first, before they have their invoice key.
  has_many :customer_invoice_lines, -> { order(:position, :created_at) },
    inverse_of: :customer_invoice_bundle, autosave: false
  has_many :credit_note_bundles, dependent: :restrict_with_exception

  monetize :unit_price_cents

  # Set only by StorefrontOrders::ConvertService: the price the website quoted
  # the visitor. Not a form field — reps still can't set a bundle's price.
  attr_accessor :quoted_price_cents

  validates :quantity, numericality: { only_integer: true, greater_than: 0, less_than_or_equal_to: MAX_QUANTITY }
  # A website order was checked when the visitor sent it; converting it later
  # (after the bundle ended, say) must still go through.
  validate :bundle_sellable, if: -> { bundle_newly_picked? && quoted_price_cents.nil? }
  validate :variant_picks_complete

  before_validation :copy_from_bundle, if: :bundle_newly_picked?
  # A new bundle is saved first by its own new lines (their belongs_to), before
  # the invoice's has_many gets to fill in the key, so take it from the invoice.
  before_save { self.customer_invoice_id ||= customer_invoice&.id }

  def total_cents
    unit_price_cents.to_i * quantity.to_i
  end

  # Bundles already returned on credit notes that aren't void (drafts count:
  # they will credit it once confirmed), leaving out +except+.
  def returned_quantity(except: nil)
    scope = credit_note_bundles.joins(:credit_note).where.not(credit_notes: { status: "void" })
    scope = scope.where.not(credit_note_id: except.id) if except&.persisted?
    scope.sum(:quantity)
  end

  def returnable_quantity(except: nil)
    [quantity.to_i - returned_quantity(except: except), 0].max
  end

  # What the customer paid for one of these, after its share of the invoice
  # discount (an average when sold several times; the credit note cuts exact).
  def paid_per_bundle_cents
    return 0 if quantity.to_i <= 0

    (customer_invoice_lines.sum { |l| l.line_total_cents.to_i - l.discount_share_cents.to_i }.to_d / quantity.to_i).round
  end

  # The bundle was just added, or swapped for another one: take its current
  # name, price and products.
  def bundle_newly_picked?
    new_record? || will_save_change_to_bundle_id?
  end

  # Public: Sales::BundleLines runs (from the invoice's before_validation)
  # before this record's own callbacks, and needs the price already copied.
  def copy_from_bundle
    return if bundle.nil?

    self.name = bundle.name
    self.unit_price_cents = quoted_price_cents.nil? ? bundle.price_cents : quoted_price_cents.to_i
    # Units per bundle of each "any version" item, as the bundle has them now.
    self.variant_picks = bundle.bundle_items.select(&:family_item?).to_h do |item|
      [item.product_family_id, { "per" => item.quantity.to_i, "picks" => {} }]
    end
    apply_posted_picks
  end

  # variant_picks: { family_id => { "per" => units per bundle, "picks" =>
  # { ingredient_id => units, over all bundles on this row } } }. The form
  # (and the website) post only the picks, as JSON { family_id => { ingredient_id => units } }.
  def variant_picks_json=(json)
    parsed = json.is_a?(Hash) ? json : (JSON.parse(json.to_s.presence || "{}") rescue {})
    @posted_picks = parsed.is_a?(Hash) ? parsed.transform_keys(&:to_s) : {}
    apply_posted_picks unless bundle_newly_picked?
  end

  def variant_picks_json
    variant_picks.to_h { |family_id, entry| [family_id, entry["picks"] || {}] }.to_json
  end

  def variant_picks?
    variant_picks.present?
  end

  # Units of a family this row must have picked: per bundle × bundles.
  def required_units(family_id)
    variant_picks.dig(family_id.to_s, "per").to_i * quantity.to_i
  end

  def picked_units(family_id)
    (variant_picks.dig(family_id.to_s, "picks") || {}).values.sum(&:to_i)
  end

  private

  def apply_posted_picks
    return if @posted_picks.nil?

    self.variant_picks = variant_picks.to_h do |family_id, entry|
      picks = (@posted_picks[family_id] || {}).to_h
        .transform_keys(&:to_s).transform_values { |units| units.to_s.to_i }
        .select { |_, units| units.positive? }
      [family_id, entry.merge("picks" => picks)]
    end
  end

  # Every "any version" item fully picked, from that family's active products.
  def variant_picks_complete
    return if marked_for_destruction? || variant_picks.blank?

    families = ProductFamily.where(id: variant_picks.keys).index_by { |f| f.id.to_s }
    variant_picks.each do |family_id, entry|
      family = families[family_id]
      picks = entry["picks"] || {}
      allowed = family ? family.sellable_variants.where(id: picks.keys).pluck(:id).map(&:to_s) : []
      if (picks.keys - allowed).any?
        errors.add(:base, :variant_not_in_family, bundle: name.presence || bundle&.name, family: family&.name)
      elsif picked_units(family_id) != required_units(family_id)
        errors.add(:base, :variant_picks_incomplete, bundle: name.presence || bundle&.name, family: family&.name,
                   required: required_units(family_id), picked: picked_units(family_id))
      end
    end
  end

  def bundle_sellable
    return if bundle.nil?

    date = customer_invoice&.invoice_date || Date.current
    errors.add(:bundle, :not_available, name: bundle.name) unless bundle.available_on?(date)
    errors.add(:bundle, :empty, name: bundle.name) if bundle.bundle_items.empty?
  end
end
