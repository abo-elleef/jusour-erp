# frozen_string_literal: true

module Admin
  module Locations
    # The zones a branch delivers self-orders to, each with its own fee.
    class DeliveryAreasController < Admin::BaseController
      STATUSES = %w[active inactive].freeze

      before_action :set_location
      before_action :set_delivery_area, only: %i[edit update destroy]

      def index
        authorize DeliveryArea
        @sort = DeliveryArea::INDEX_SORTABLE_COLUMNS.include?(params[:sort].to_s) ? params[:sort].to_s : DeliveryArea::INDEX_DEFAULT_SORT
        @direction = params[:dir].to_s == "desc" ? "desc" : "asc"
        @search = params[:q].to_s.strip
        @status = STATUSES.include?(params[:status].to_s) ? params[:status].to_s : nil

        scope = @location.delivery_areas
        if @search.present?
          term = "%#{DeliveryArea.sanitize_sql_like(@search)}%"
          scope = scope.where("delivery_areas.name ILIKE :t OR delivery_areas.name_ar ILIKE :t", t: term)
        end
        scope = scope.where(active: @status == "active") if @status
        @filtered = @search.present? || @status.present?

        @pagy, @delivery_areas = pagy(:offset, scope.order(@sort => @direction, name: :asc, id: :asc), limit: 25)
      end

      def new
        @delivery_area = @location.delivery_areas.new(position: next_position)
        authorize @delivery_area
      end

      def create
        @delivery_area = @location.delivery_areas.new(delivery_area_params)
        authorize @delivery_area
        if @delivery_area.save
          redirect_to admin_location_delivery_areas_path(@location), notice: t("flash.delivery_area.created")
        else
          render :new, status: :unprocessable_entity
        end
      end

      def edit
        authorize @delivery_area
      end

      def update
        authorize @delivery_area
        if @delivery_area.update(delivery_area_params)
          redirect_to admin_location_delivery_areas_path(@location), notice: t("flash.delivery_area.updated")
        else
          render :edit, status: :unprocessable_entity
        end
      end

      # Orders keep their own copy of the fee, so removing an area never changes
      # a past order. Deactivate instead to hide it while keeping it for later.
      def destroy
        authorize @delivery_area
        @delivery_area.destroy!
        redirect_to admin_location_delivery_areas_path(@location), notice: t("flash.delivery_area.removed")
      end

      # Every area of the branch with its minutes on the road, saved together.
      def times
        authorize DeliveryArea, :update?
        @delivery_areas = @location.delivery_areas.ordered.to_a
      end

      def update_times
        authorize DeliveryArea, :update?
        minutes = params.fetch(:minutes, {}).permit!.to_h
        @delivery_areas = @location.delivery_areas.ordered.to_a
        @delivery_areas.each { |area| area.delivery_minutes = minutes[area.id].presence if minutes.key?(area.id) }

        if @delivery_areas.map(&:valid?).all?
          DeliveryArea.transaction { @delivery_areas.select(&:changed?).each(&:save!) }
          redirect_to admin_location_delivery_areas_path(@location), notice: t("flash.delivery_area.times_updated")
        else
          render :times, status: :unprocessable_entity
        end
      end

      # One offer for every ticked area, or the offer taken off them.
      def discounts
        authorize DeliveryArea, :update?
        load_discount_page
      end

      def update_discounts
        authorize DeliveryArea, :update?
        load_discount_page
        @discount = discount_params
        chosen = @delivery_areas.select { |area| @selected_ids.include?(area.id) }
        @errors = [t("admin.delivery_areas.errors.no_areas_picked")] if chosen.empty?
        @errors = [t("admin.delivery_areas.errors.no_discount_type")] if @errors.empty? && !params.key?(:remove) && @discount[:discount_type].blank?
        return render(:discounts, status: :unprocessable_entity) if @errors.any?

        chosen.each { |area| area.assign_attributes(params.key?(:remove) ? { discount_type: nil } : @discount) }
        @errors = chosen.reject(&:valid?).flat_map { |area| area.errors.full_messages }.uniq
        if @errors.any?
          chosen.each(&:restore_attributes) # list the offers really in force
          return render(:discounts, status: :unprocessable_entity)
        end

        DeliveryArea.transaction { chosen.each(&:save!) }
        redirect_to admin_location_delivery_areas_path(@location),
                    notice: t(params.key?(:remove) ? "flash.delivery_area.discounts_removed" : "flash.delivery_area.discounts_updated")
      end

      private

      def load_discount_page
        @delivery_areas = @location.delivery_areas.ordered.to_a
        @selected_ids = Array(params[:area_ids]).map(&:to_s)
        @discount = {}
        @errors = []
      end

      def discount_params
        params.permit(:discount_type, :discount_value, :discount_starts_at, :discount_ends_at).to_h.symbolize_keys
      end

      def set_location
        @location = Location.branches.find(params[:location_id])
      end

      def set_delivery_area
        @delivery_area = @location.delivery_areas.find(params[:id])
      end

      def next_position
        (@location.delivery_areas.maximum(:position) || 0) + 1
      end

      def delivery_area_params
        params.require(:delivery_area).permit(:name, :name_ar, :fee_pounds, :delivery_minutes, :active, :position, :shipping_company_id,
                                              :discount_type, :discount_value, :discount_starts_at, :discount_ends_at)
      end
    end
  end
end
