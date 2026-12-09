# frozen_string_literal: true

module Admin
  # The settings card on Menu > Upsell (UpsellSettings). Each change saves on its
  # own and the card is swapped in place.
  class UpsellSettingsController < BaseController
    def update
      authorize UpsellRule, :update?
      @upsell_settings = UpsellSettings.current
      saved = @upsell_settings.update(settings_params)

      if turbo_frame_request?
        render partial: "admin/upsell_rules/settings", locals: { settings: @upsell_settings },
               status: (saved ? :ok : :unprocessable_entity)
      else
        redirect_to admin_upsell_rules_path, (saved ? :notice : :alert) => t(saved ? "flash.upsell_settings.saved" : "flash.upsell_settings.failed")
      end
    end

    private

    def settings_params
      params.require(:upsell_settings).permit(:upsell_pos_enabled, :upsell_call_center_enabled, :upsell_online_enabled,
                                              :upsell_max_shown, :upsell_pos_trigger)
    end
  end
end
