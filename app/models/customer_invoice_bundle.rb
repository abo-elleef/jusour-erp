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

  monetize :unit_price_cents

  # Set only by StorefrontOrders::ConvertService: the price the website quoted
  # the visitor. Not a form field — reps still can't set a bundle's price.
  attr_accessor :quoted_price_cents

  validates :quantity, numericality: { only_integer: true, greater_than: 0, less_than_or_equal_to: MAX_QUANTITY }
  # A website order was checked when the visitor sent it; converting it later
  # (after the bundle ended, say) must still go through.
  validate :bundle_sellable, if: -> { bundle_newly_picked? && quoted_price_cents.nil? }

  before_validation :copy_from_bundle, if: :bundle_newly_picked?
  # A new bundle is saved first by its own new lines (their belongs_to), before
  # the invoice's has_many gets to fill in the key, so take it from the invoice.
  before_save { self.customer_invoice_id ||= customer_invoice&.id }

  def total_cents
    unit_price_cents.to_i * quantity.to_i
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
  end

  private

  def bundle_sellable
    return if bundle.nil?

    date = customer_invoice&.invoice_date || Date.current
    errors.add(:bundle, :not_available, name: bundle.name) unless bundle.available_on?(date)
    errors.add(:bundle, :empty, name: bundle.name) if bundle.bundle_items.empty?
  end
end
