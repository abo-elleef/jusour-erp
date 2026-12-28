# frozen_string_literal: true

module Admin
  class LocationsController < BaseController
    include PrintableQrPoster

    before_action :set_location, only: %i[show edit update destroy qr_code]

    def index
      authorize Location
      @locations = policy_scope(Location).ordered
      # Counted the way the location's own page counts them, one query each.
      @ingredients_counts = IngredientLocation.where(location: @locations.unscope(:order))
                                              .joins(ingredient: :ingredient_category).group(:location_id).count
      @menu_items_counts = LocationMenuItem.where(location: @locations.unscope(:order))
                                           .joins(menu_item: :category).group(:location_id).count
    end

    def show
      authorize @location
      @ingredients_count = @location.ingredient_locations.joins(ingredient: :ingredient_category).count
      menu_items = @location.location_menu_items.joins(menu_item: :category)
      @menu_items_count = menu_items.count
      @available_count = menu_items.available.count
    end

    # The public menu's QR code, to print and hang in the branch.
    def qr_code
      authorize @location, :show?
      raise ActiveRecord::RecordNotFound unless @location.publicly_accessible?

      render_qr_poster(
        url: Current.company.menu_domain_url(@location) ||
             public_menu_url(company_slug: Current.company.slug, location_slug: @location.slug, **public_host_options),
        kind: :menu,
        logo: ::Printing::ReceiptLogo.attachment_for(location: @location, company: Current.company),
        subtitle: (@location.name if Location.publicly_accessible.many?)
      )
    end

    def new
      @location = Location.new
      authorize @location
    end

    def create
      @location = Location.new(location_params)
      authorize @location
      if @location.save
        redirect_to admin_location_path(@location), notice: t("flash.location.created")
      else
        render :new, status: :unprocessable_entity
      end
    end

    def edit
      authorize @location
    end

    def update
      authorize @location
      if @location.update(location_params)
        redirect_to admin_location_path(@location), notice: t("flash.location.updated")
      else
        render :edit, status: :unprocessable_entity
      end
    end

    def destroy
      authorize @location
      if @location.history?
        redirect_to new_admin_location_merge_path(@location), alert: t("admin.locations.delete_blocked", name: @location.name)
      elsif @location.destroy
        redirect_to admin_locations_path, notice: t("flash.location.removed")
      else
        redirect_to admin_location_path(@location), alert: @location.errors.full_messages.to_sentence
      end
    end

    private

    def set_location
      @location = Location.find(params[:id])
    end

    def location_params
      params.require(:location).permit(
        :name, :slug, :location_type, :address, :phone, :whatsapp_number,
        :active, :position, :public_menu_enabled, :deposit_treasury_id,
        :cash_over_treasury_id, :cash_over_income_category_id, :cash_short_expense_category_id,
        :cash_variance_alert_pounds, :blind_drawer_close, :food_cost_target_pct,
        :default_production_location, :default_sales_location, :table_count, :table_service, :free_table_on_payment, :pickup_customer_mode, :table_customer_mode, :receipt_claim_qr, :require_delivery_area, :pos_top_sellers_enabled, :online_top_sellers_enabled, :receipt_logo, :remove_receipt_logo,
        :edit_orders_pin, :void_orders_pin, :discount_pin, :add_only_edits_without_pin,
        :online_ordering_enabled, :call_center_enabled, :storefront_orders_enabled, :online_open_time, :online_close_time,
        :online_tracking_enabled, :online_accept_timeout_minutes, :online_max_order_pounds, :online_prep_min_minutes, :online_prep_max_minutes,
        online_payment_methods_attributes: %i[id payment_method enabled requires_proof pay_to],
        top_seller_pinned_item_ids: []
      )
    end
  end
end
