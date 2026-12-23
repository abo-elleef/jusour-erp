# frozen_string_literal: true

module Admin
  class SettingsController < BaseController
    before_action :authorize_settings

    def index
      @loyalty_redeem_threshold = Setting.get_int("loyalty_redeem_threshold", 100)
      @print_routing = Setting.get("print_routing", Printing::Config::ROUTING_CLIENT)
      @print_agent_port = Setting.get_int("print_agent_port", Printing::Config::DEFAULT_AGENT_PORT)
      @print_agent_token = Setting.get("print_agent_token", "")
      @receipt_footer_text = Printing::Config.receipt_footer_text
      @app_setting = Current.company.company_setting || CompanySetting.new
      @receipt_logo = Current.company.company_setting&.receipt_logo
      @restrict_stock_transfers_to_source = Setting.restrict_stock_transfers_to_source?
      @allow_fractional_sales_quantities = Setting.allow_fractional_sales_quantities?
      @require_eleven_digit_phones = Setting.require_eleven_digit_phones?
      @drawer_close_mode = Setting.drawer_close_mode
      @pos_discount_enabled = Setting.pos_discount_enabled?
      @pos_discount_max_percent = Setting.pos_discount_max_percent
      @pos_discount_rounding_cents = Setting.pos_discount_rounding_cents
      @pos_discount_rounding_direction = Setting.pos_discount_rounding_direction
      @payroll_days_base = Current.company.payroll_days_base
      @max_off_days_per_month = Current.company.max_off_days_per_month
      @lead_first_follow_up_days = Setting.lead_first_follow_up_days
      @lead_follow_up_every_days = Setting.lead_follow_up_every_days
      @customer_follow_up_every_days = Setting.customer_follow_up_every_days
      @notification_levels = ::Notifications::Levels.all
      @online_prep_min_minutes, @online_prep_max_minutes = Current.company.company_setting&.online_prep_minutes
      @tax_rates = TaxRate.ordered
    end

    def update
      authorize Setting, :update?, policy_class: SettingPolicy
      if params[:loyalty_redeem_threshold].present?
        Setting.set("loyalty_redeem_threshold", params[:loyalty_redeem_threshold].to_i)
      end
      if params[:print_routing].present?
        Setting.set("print_routing", params[:print_routing])
      end
      if params[:print_agent_port].present?
        Setting.set("print_agent_port", params[:print_agent_port].to_i)
      end
      if params.key?(:restrict_stock_transfers_to_source)
        Setting.set("restrict_stock_transfers_to_source", params[:restrict_stock_transfers_to_source])
      end
      if params.key?(:allow_fractional_sales_quantities)
        Setting.set("allow_fractional_sales_quantities", params[:allow_fractional_sales_quantities])
      end
      if params.key?(:require_eleven_digit_phones)
        Setting.set("require_eleven_digit_phones", params[:require_eleven_digit_phones])
      end
      %w[lead_first_follow_up_days lead_follow_up_every_days customer_follow_up_every_days].each do |key|
        next unless params.key?(key)

        # Blank means off. The arabic-numerals controller converts digits as
        # the user types; convert here too in case JS didn't run.
        days = arabic_digits(params[key]).to_i
        Setting.set(key, days.clamp(0, 365))
      end
      if params.key?(:payroll_days_base)
        days = arabic_digits(params[:payroll_days_base]).to_i
        if days.between?(1, 31) && days != Current.company.payroll_days_base
          Setting.set("payroll_days_base", days)
          # The daily rate changed for everyone: open months' day-based
          # bonuses and penalties follow it.
          ::Accounting::RecalculatePayrollAdjustments.call(users: Current.company.reload.users.to_a)
        end
      end
      if params.key?(:max_off_days_per_month)
        Setting.set("max_off_days_per_month", arabic_digits(params[:max_off_days_per_month]).to_i.clamp(0, 31))
      end
      if params.key?(:pos_discount_enabled)
        Setting.set("pos_discount_enabled", params[:pos_discount_enabled])
      end
      if params.key?(:pos_discount_max_percent)
        percent = arabic_digits(params[:pos_discount_max_percent]).tr("٫", ".").to_d
        Setting.set("pos_discount_max_percent", percent.clamp(0, 100).round(2))
      end
      if Setting::POS_DISCOUNT_ROUNDING_DIRECTIONS.include?(params[:pos_discount_rounding_direction].to_s)
        Setting.set("pos_discount_rounding_direction", params[:pos_discount_rounding_direction])
      end
      if params.key?(:pos_discount_rounding)
        pounds = arabic_digits(params[:pos_discount_rounding]).tr("٫", ".").to_d
        Setting.set("pos_discount_rounding_cents", (pounds.clamp(0, 1000) * 100).round.to_i)
      end
      if Setting::DRAWER_CLOSE_MODES.include?(params[:drawer_close_mode])
        Setting.set("drawer_close_mode", params[:drawer_close_mode])
      end
      update_notification_levels if params[:notification_levels].present?
      Setting.set("print_agent_token", params[:print_agent_token].to_s) if params.key?(:print_agent_token)
      Setting.set("receipt_footer_text", params[:receipt_footer_text].to_s.strip) if params.key?(:receipt_footer_text)
      if (params[:receipt_logo].present? || params[:remove_receipt_logo].present?) && !update_receipt_logo
        return redirect_to admin_settings_path, alert: @logo_error
      end
      if (params.key?(:app_name) || params[:app_icon].present? || params[:remove_app_icon].present?) && !update_app
        return redirect_to admin_settings_path, alert: @app_error
      end

      if params.key?(:online_prep_min_minutes) && !update_online_prep_time
        return redirect_to admin_settings_path, alert: @prep_time_error
      end

      redirect_to admin_settings_path, notice: t("flash.settings.updated")
    end

    private

    def arabic_digits(value)
      value.to_s.tr("٠١٢٣٤٥٦٧٨٩", "0123456789")
    end

    # Overrides only; a kind set back to its default drops out (Notifications::Levels).
    def update_notification_levels
      setting = CompanySetting.current_or_initialize
      setting.notification_levels = ::Notifications::Levels.sanitize(params[:notification_levels].to_unsafe_h)
      setting.save!
    end

    # Returns false (with the error message in @logo_error) when the upload is rejected.
    def update_receipt_logo
      setting = CompanySetting.current_or_initialize
      setting.receipt_logo = params[:receipt_logo] if params[:receipt_logo].present?
      setting.remove_receipt_logo = params[:remove_receipt_logo]
      return true if setting.save

      @logo_error = setting.errors.full_messages.to_sentence
      false
    end

    # Both blank turns the expected time off. Returns false, with the message in
    # @prep_time_error, when the two don't make a from-to range.
    def update_online_prep_time
      setting = CompanySetting.current_or_initialize
      setting.online_prep_min_minutes = arabic_digits(params[:online_prep_min_minutes]).presence
      setting.online_prep_max_minutes = arabic_digits(params[:online_prep_max_minutes]).presence
      return true if setting.save

      @prep_time_error = setting.errors.full_messages.to_sentence
      false
    end

    # The installed phone app (InstalledApp). Returns false, with the message in
    # @app_error, when the name or the upload is rejected.
    def update_app
      setting = CompanySetting.current_or_initialize
      setting.app_name = params[:app_name].to_s.squish if params.key?(:app_name)
      setting.app_icon = params[:app_icon] if params[:app_icon].present?
      setting.remove_app_icon = params[:remove_app_icon]
      return true if setting.save

      @app_error = setting.errors.full_messages.to_sentence
      false
    end

    def authorize_settings
      authorize Setting, :index?, policy_class: SettingPolicy
    end
  end
end
