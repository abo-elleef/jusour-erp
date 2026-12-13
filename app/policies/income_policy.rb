# frozen_string_literal: true

class IncomePolicy < AccountingPolicy
  def update?
    admin? && !record.is_auto_generated?
  end

  # Deleting takes the money back: accounting:void_documents, as voiding a voucher.
  def destroy?
    user.can?("accounting:void_documents") && !record.is_auto_generated?
  end
end
