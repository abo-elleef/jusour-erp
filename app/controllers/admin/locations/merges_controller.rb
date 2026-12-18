# frozen_string_literal: true

module Admin
  module Locations
    # Close a location for good: choose where its records go, see what the stock
    # becomes, confirm. The work is ::Locations::Merge.
    class MergesController < Admin::BaseController
      before_action :set_location

      def new
        @targets = targets.to_a
        @target = chosen_target
        @counts = record_counts
        return unless @target

        @merge = ::Locations::Merge.new(source: @location, target: @target, by: current_user)
        @refusal = @merge.refusal
        @stock = @merge.stock_preview
      end

      def create
        target = chosen_target
        ::Locations::Merge.new(source: @location, target: target, by: current_user).call
        redirect_to admin_location_path(target),
          notice: t("admin.locations.merge.done", source: @location.name, target: target.name)
      rescue ::Locations::Merge::Error => e
        redirect_to new_admin_location_merge_path(@location, target_id: target&.id), alert: e.message
      end

      private

      def set_location
        @location = policy_scope(::Location).find(params[:location_id])
        authorize @location, :destroy?
      end

      def targets
        policy_scope(::Location).active.where.not(id: @location.id).ordered
      end

      def chosen_target
        targets.find_by(id: params[:target_id]) if params[:target_id].present?
      end

      def record_counts
        {
          orders: %i[orders],
          invoices: %i[customer_invoices vendor_invoices credit_notes vendor_credit_notes],
          journal_entries: %i[journal_entries],
          expenses: %i[expenses incomes],
          stock_movements: %i[stock_adjustments],
          leads: %i[leads],
          staff: %i[user_locations]
        }.transform_values { |names| names.sum { |name| @location.public_send(name).count } }
      end
    end
  end
end
