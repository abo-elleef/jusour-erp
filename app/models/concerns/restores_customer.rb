# frozen_string_literal: true

# A deleted customer who buys again is a customer again: linking one to an order
# or an invoice restores them. Their phone still belongs to their old record
# (it is unique), so the register finds that record rather than making a new one.
module RestoresCustomer
  extend ActiveSupport::Concern

  included do
    after_save :restore_deleted_customer, if: -> { saved_change_to_customer_id? && customer_id.present? }
  end

  private

  def restore_deleted_customer
    customer.restore!(by: user) if customer&.deleted?
  end
end
