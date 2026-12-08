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

  before_validation { self.name = customer_invoice_bundle&.name if customer_invoice_bundle }
  before_save { self.credit_note_id ||= credit_note&.id }
end
