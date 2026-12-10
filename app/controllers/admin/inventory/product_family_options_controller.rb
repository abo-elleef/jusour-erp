# frozen_string_literal: true

module Admin
  module Inventory
    # A family's options ("Shade") and their values ("A1", "A2"): add an
    # option, rename it and add values (typed or from a saved list), remove a
    # value or option no variant uses.
    class ProductFamilyOptionsController < BaseController
      before_action { require_feature!(:variants) }
      before_action -> { authorize_inventory!(:manage_settings) }
      before_action :set_family
      before_action :set_option, only: %i[update destroy destroy_value]

      def create
        option = @family.product_options.new(name: params.dig(:product_option, :name).to_s.squish)
        ProductFamily.transaction do
          option.save!
          option.add_values!(submitted_values)
        end
        back notice: t("inventory.product_families.flash.option_added")
      rescue ActiveRecord::RecordInvalid => e
        back alert: e.record.errors.full_messages.to_sentence
      end

      def update
        ProductFamily.transaction do
          name = params.dig(:product_option, :name).to_s.squish
          @option.update!(name: name) if name.present? && name != @option.name
          @option.add_values!(submitted_values)
        end
        back notice: t("inventory.product_families.flash.option_updated")
      rescue ActiveRecord::RecordInvalid => e
        back alert: e.record.errors.full_messages.to_sentence
      end

      def destroy
        if @option.destroy
          back notice: t("inventory.product_families.flash.option_removed")
        else
          back alert: t("inventory.product_families.flash.option_in_use")
        end
      end

      def destroy_value
        value = @option.product_option_values.find(params[:value_id])
        if value.destroy
          back notice: t("inventory.product_families.flash.value_removed")
        else
          back alert: t("inventory.product_families.flash.value_in_use", value: value.name)
        end
      end

      private

      def set_family
        @family = ProductFamily.find(params[:product_family_id])
      end

      def set_option
        @option = @family.product_options.find(params[:id])
      end

      # Typed values plus the values of a picked saved list.
      def submitted_values
        typed = OptionPreset.split_values(params.dig(:product_option, :values))
        preset = OptionPreset.find_by(id: params.dig(:product_option, :preset_id)) if params.dig(:product_option, :preset_id).present?
        typed + Array(preset&.values)
      end

      def back(**flash)
        redirect_to admin_inventory_product_family_path(@family), **flash
      end
    end
  end
end
