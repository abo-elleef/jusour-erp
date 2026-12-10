# frozen_string_literal: true

module Admin
  module Inventory
    # Saved value lists ("our shade range", "S M L XL") a company reuses when it
    # sets up a family's option. None are seeded.
    class OptionPresetsController < BaseController
      before_action { require_feature!(:variants) }
      before_action -> { authorize_inventory!(:manage_settings) }, except: :index
      before_action :set_preset, only: %i[edit update destroy]

      def index
        @presets = OptionPreset.ordered
      end

      def new
        @preset = OptionPreset.new
      end

      def create
        @preset = OptionPreset.new(preset_params)
        if @preset.save
          redirect_to admin_inventory_option_presets_path, notice: t("inventory.option_presets.flash.created")
        else
          render :new, status: :unprocessable_entity
        end
      end

      def edit; end

      def update
        if @preset.update(preset_params)
          redirect_to admin_inventory_option_presets_path, notice: t("inventory.option_presets.flash.updated")
        else
          render :edit, status: :unprocessable_entity
        end
      end

      def destroy
        @preset.destroy!
        redirect_to admin_inventory_option_presets_path, notice: t("inventory.option_presets.flash.deleted")
      end

      private

      def set_preset
        @preset = OptionPreset.find(params[:id])
      end

      def preset_params
        params.require(:option_preset).permit(:name, :values_text)
      end
    end
  end
end
