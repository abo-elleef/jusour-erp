# frozen_string_literal: true

module Admin
  # The company's own WhatsApp sender (WhatsappAccount) and the public-menu
  # sign-in switch (docs/plans/whatsapp-customer-sign-in.md, setup steps B7–B8).
  # Owner only: it holds the token to the company's Meta account.
  class WhatsappAccountsController < BaseController
    before_action :require_owner
    before_action :set_account

    def edit
      load_page
    end

    def update
      @account.assign_attributes(account_params.except(:access_token))
      token = account_params[:access_token].to_s.strip
      @account.access_token = token if token.present?
      if @account.save
        redirect_to edit_admin_whatsapp_account_path, notice: t("whatsapp_accounts.flash.saved")
      else
        load_page
        render :edit, status: :unprocessable_content
      end
    end

    # The Customer sign-in switch; refused while no sender is ready.
    def customer_sign_in
      turn_on = ActiveModel::Type::Boolean.new.cast(params[:customer_sign_in])
      if turn_on && ::Whatsapp::Sender.for(Current.company).nil?
        return redirect_to edit_admin_whatsapp_account_path, alert: t("whatsapp_accounts.flash.no_sender")
      end

      Setting.set("customer_sign_in", turn_on)
      redirect_to edit_admin_whatsapp_account_path, notice: t("whatsapp_accounts.flash.saved")
    end

    # Sends a real code to a typed phone through this account (enabled or
    # not), so the setup can be proven before customers see it.
    def test
      phone = ::Phones::EgyptianMobile.normalize(params[:phone])
      return redirect_to(edit_admin_whatsapp_account_path, alert: t("whatsapp_accounts.flash.bad_phone")) unless phone
      unless @account.persisted? && @account.phone_number_id.present? && @account.access_token.present?
        return redirect_to edit_admin_whatsapp_account_path, alert: t("whatsapp_accounts.flash.not_set_up")
      end

      client = ::Whatsapp::CloudApi.new(phone_number_id: @account.phone_number_id, access_token: @account.access_token,
                                        template: @account.auth_template_name)
      client.send_auth_code(phone: phone, code: format("%06d", SecureRandom.random_number(1_000_000)), locale: I18n.locale)
      @account.update_columns(last_test_at: Time.current, last_test_error: nil)
      redirect_to edit_admin_whatsapp_account_path, notice: t("whatsapp_accounts.flash.test_sent")
    rescue ::Whatsapp::Error => e
      @account.update_columns(last_test_at: Time.current, last_test_error: e.message.first(250))
      redirect_to edit_admin_whatsapp_account_path, alert: t("whatsapp_accounts.flash.test_failed")
    end

    private

    def set_account
      @account = WhatsappAccount.current || WhatsappAccount.new
    end

    def load_page
      @sender = ::Whatsapp::Sender.for(Current.company)
      @sign_in_on = Setting.customer_sign_in?
      month = CustomerPhoneCode.since(Time.current.beginning_of_month)
      @codes_this_month = month.group(:sender).count
    end

    def account_params
      params.require(:whatsapp_account)
            .permit(:enabled, :phone_number_id, :business_account_id, :access_token, :auth_template_name, :display_name)
    end

    def require_owner
      return if current_user.owner?

      flash[:alert] = t("flash.access_denied")
      redirect_to admin_settings_path
    end
  end
end
