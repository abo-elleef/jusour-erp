# frozen_string_literal: true

class ExpensePolicy < AccountingPolicy
  # A drawer paid-out is changed from its drawer (Accounting::DrawerPaidOuts),
  # which re-syncs the drawer's expected cash; editing it here would not.
  def update?
    admin? && !record.is_auto_generated? && !record.drawer_paid_out?
  end

  # Deleting takes the money back: accounting:void_documents, as voiding a voucher.
  def destroy?
    user.can?("accounting:void_documents") && !record.is_auto_generated? && !record.drawer_paid_out?
  end
end
