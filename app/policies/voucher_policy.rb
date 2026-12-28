# frozen_string_literal: true

# A voucher is a document, not a draft. It is issued or it is voided and
# reissued. The one thing that can be changed is where a voucher for a category is
# counted (category, branch, notes), by whoever may edit an expense. Voiding takes the cash back, so it needs its own permission,
# accounting:void_documents (owner and accountant roles by default; any role
# can be given it).
class VoucherPolicy < AccountingPolicy
  def update?
    super && record.direct? && !record.voided?
  end

  def destroy?
    return false if record.is_a?(Voucher) && (record.backfilled? || record.voided?)
    return false if record.is_a?(Voucher) && (record.drawer_variance_document? || record.order_refund? ||
                                              record.payroll_payout? || record.drawer_paid_out? ||
                                              record.pays_system_record? || record.customer_invoice_payment?)

    user.can?("accounting:void_documents")
  end
end
