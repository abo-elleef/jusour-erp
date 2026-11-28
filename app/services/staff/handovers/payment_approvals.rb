# frozen_string_literal: true

module Staff
  module Handovers
    # Payment methods this person approves payments for. Without a handover a
    # method whose only approver left falls back to everyone holding
    # sales:confirm_payments, or to nobody. Where the successor already
    # approves the method, the retiree's row is simply removed.
    class PaymentApprovals < Base
      KEY = "payment_approvals"

      def scope
        ::Sales::PaymentMethodApprover.where(user_id: user.id)
      end

      def move!(approver, to:, by: nil)
        taken = ::Sales::PaymentMethodApprover
          .exists?(sales_payment_method_id: approver.sales_payment_method_id, user_id: to.id)
        taken ? approver.destroy! : approver.update!(user: to)
      end

      def path(helpers)
        helpers.admin_sales_payment_methods_path
      end
    end
  end
end
