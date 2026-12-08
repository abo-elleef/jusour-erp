# frozen_string_literal: true

module Admin
  module Sales
    # The company's own Paymob account (card payment on the website). Owner
    # only: it holds the keys to the company's merchant account.
    class PaymobAccountsController < BaseController
      before_action :require_owner
      before_action :set_account

      def edit
        load_form_data
      end

      def update
        if ::Paymob::AccountSetup.call(account: @account, params: account_params)
          redirect_to edit_admin_sales_paymob_account_path, notice: t("sales.paymob_account.flash.saved")
        else
          load_form_data
          render :edit, status: :unprocessable_entity
        end
      end

      # Proves the API key works by asking Paymob for an auth token. The secret
      # and HMAC keys are proven by the first test payment.
      def check
        ::Paymob::Client.new(@account).auth_token
        @account.update_columns(last_checked_at: Time.current, last_check_error: nil)
        redirect_to edit_admin_sales_paymob_account_path, notice: t("sales.paymob_account.flash.check_ok")
      rescue ::Paymob::Error => e
        @account.update_columns(last_checked_at: Time.current, last_check_error: e.message.first(250)) if @account.persisted?
        redirect_to edit_admin_sales_paymob_account_path, alert: t("sales.paymob_account.flash.check_failed")
      end

      private

      def set_account
        @account = PaymentGatewayAccount.paymob || PaymentGatewayAccount.new(provider: "paymob")
      end

      def load_form_data
        @treasuries = Treasury.active.payable.ordered
      end

      def account_params
        params.require(:payment_gateway_account)
              .permit(:enabled, :mode, :card_integration_id, :treasury_id, :secret_key, :public_key, :api_key, :hmac_secret)
      end

      def require_owner
        return if current_user.owner?

        flash[:alert] = t("flash.access_denied")
        redirect_to admin_sales_customer_invoices_path
      end
    end
  end
end
