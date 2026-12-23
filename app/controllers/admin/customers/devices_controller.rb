# frozen_string_literal: true

module Admin
  module Customers
    # Signs a customer out of one remembered phone (CustomerDevice), e.g. a lost
    # phone. The customer can always sign in again with a new WhatsApp code.
    class DevicesController < Admin::BaseController
      def destroy
        customer = ::Customer.find(params[:customer_id])
        authorize customer, :update?
        customer.customer_devices.find(params[:id]).sign_out!
        redirect_to admin_customer_path(customer), notice: t("customers.devices.signed_out")
      end
    end
  end
end
