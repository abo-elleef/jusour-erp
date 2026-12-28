# frozen_string_literal: true

module Sales
  # Unlike Accounting::NotifyService/Inventory::NotifyService (which notify a
  # hardcoded role list — `Notification.manager_recipients`), this resolves
  # recipients by the actual permission grant. sales:confirm_payments is a
  # configurable permission (an owner can grant or revoke it per role), so a
  # hardcoded role list would silently drift from "whoever can actually
  # approve" the moment it's customized.
  class NotifyService
    # The method's own approvers when it has any, else every holder of
    # sales:confirm_payments — the rule lives in Sales::PaymentApproval.
    # One alert per payment waiting, to that payment's own approvers.
    def self.deliver_payment_pending(invoice)
      waiting = if invoice.split?
                  invoice.pending_payments.map { |payment| [payment.sales_payment_method, payment.amount_cents] }
                else
                  # What to look for in the wallet: the total less any part the
                  # customer's credit pays.
                  [[invoice.sales_payment_method, invoice.collect_cents]]
                end
      waiting.each do |payment_method, amount_cents|
        Sales::PaymentApproval.approvers_for_method(payment_method).find_each do |user|
          Notification.deliver!(
            recipient: user, company: invoice.company, notification_type: "sales",
            # customer_invoice_id lives in both places on purpose: top-level is
            # what Notification#customer_invoice reads (mirrors #ingredient /
            # Inventory::NotifyService's ingredient_id), inside message_params is
            # what ApplicationHelper#notification_message reads to link the
            # invoice number inline in the message body.
            params: { message_key: "customer_invoice_payment_pending",
                      message_params: { invoice_number: invoice.invoice_number,
                                        customer_name: invoice.customer&.display_name,
                                        collect_cents: amount_cents,
                                        customer_invoice_id: invoice.id }.deep_stringify_keys,
                      customer_invoice_id: invoice.id }
          )
        end
      end
    end

    # Every active user in the current company whose role holds this
    # permission key. Relies on Current.company already being set (same
    # assumption the existing NotifyServices make) — Role/User are both
    # Tenantable, so this is already scoped to it.
    #
    # Resolves roles the way User#effective_role does: by the assigned role_id
    # first, and by the role string only for users with no role_id. Matching on
    # the string alone missed every user on a custom role, whose string is just
    # "custom".
    def self.recipients_for(permission_key)
      roles = Role.where("permissions @> ?", [permission_key].to_json)
      by_assigned = User.where(role_id: roles.select(:id))
      by_key      = User.where(role_id: nil, role: roles.select(:key))
      by_assigned.or(by_key).where(active: true)
    end
  end
end
