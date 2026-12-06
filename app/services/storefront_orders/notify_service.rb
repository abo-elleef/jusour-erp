# frozen_string_literal: true

module StorefrontOrders
  # Tells the company about a new storefront order:
  #   - the web rep (Storefront#web_rep_user) — every order;
  #   - the payment method's approvers (Sales::PaymentApproval rule) when the
  #     visitor paid by transfer and sent a proof photo, so they can check the
  #     bank before the invoice even reaches their queue.
  # Every notification opens the web order's page.
  module NotifyService
    module_function

    def received(request)
      params = base_params(request)
      notify(request.storefront.web_rep_user, request, "storefront_order_received", params)

      return unless request.method_payment? && request.payment_proof_image.attached?

      approvers_for(request.sales_payment_method).find_each do |user|
        next if user == request.storefront.web_rep_user

        notify(user, request, "storefront_order_proof_received",
               params.merge("method" => request.sales_payment_method.name))
      end
    end

    def approvers_for(method)
      assigned = Sales::PaymentApproval.assigned_approvers(method)
      assigned.exists? ? assigned : Sales::NotifyService.recipients_for(Sales::PaymentApproval::PERMISSION)
    end

    def base_params(request)
      { "customer" => request.customer_name, "total_cents" => request.total_cents }
    end

    def notify(user, request, key, message_params)
      return if user.nil? || !user.active?

      Notification.create!(
        recipient: user, company: request.company, notification_type: "sales",
        params: { message_key: key, message_params: message_params,
                  path: Rails.application.routes.url_helpers.admin_sales_storefront_order_request_path(request) }
      )
    end
  end
end
