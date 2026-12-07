# frozen_string_literal: true

module Staff
  module Handovers
    # Customers this person is the salesperson for. Their invoices, credit
    # notes and tickets follow the customer (Sales::OwnershipScope), so the
    # successor sees the whole account; who recorded or sold each old invoice
    # stays as it was.
    class Customers < Base
      KEY = "customers"

      def scope
        Customer.where(assigned_user_id: user.id)
      end

      def move!(customer, to:, by:)
        customer.assigned_user = to
        customer.save!(validate: false)
        customer.customer_activities.create!(
          user: by, activity_type: "assignment_change", occurred_at: Time.current,
          note: I18n.t(reason == :handover ? "staff.handover.timeline_note" : "staff.retirement.timeline_note",
                       from: user.name, to: to.name)
        )
      end

      def path(helpers)
        helpers.admin_user_path(user, tab: "customers")
      end
    end
  end
end
