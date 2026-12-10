# frozen_string_literal: true

module Admin
  module Sales
    # Bundles: a fixed-price set of products sold only whole on invoices (see
    # Bundle). Setting one up sets a price, so it needs sales:manage_bundles.
    class BundlesController < BaseController
      INDEX_SORTS = {
        "name" => "bundles.name",
        "price" => "bundles.price_cents",
        "starts_on" => "bundles.starts_on",
        "ends_on" => "bundles.ends_on"
      }.freeze
      AVAILABILITIES = %w[available scheduled expired inactive].freeze

      before_action :require_bundle_permission
      before_action :set_bundle, only: %i[show edit update destroy remove_image]

      def index
        @sort = INDEX_SORTS.key?(params[:sort]) ? params[:sort] : "name"
        @direction = params[:dir] == "desc" ? "desc" : "asc"
        @availability = params[:availability].presence_in(AVAILABILITIES)
        @query = params[:q].to_s.strip

        scope = Bundle.all
        if @query.present?
          like = "%#{Bundle.sanitize_sql_like(@query)}%"
          scope = scope.where("bundles.name ILIKE :q OR bundles.name_ar ILIKE :q", q: like)
        end
        @availability_counts = AVAILABILITIES.index_with { |key| availability_scope(scope, key).count }
        scope = availability_scope(scope, @availability) if @availability
        scope = scope.includes(bundle_items: %i[ingredient product_family])
          .order(Arel.sql("#{INDEX_SORTS.fetch(@sort)} #{@direction} NULLS LAST, bundles.name ASC"))
        @pagy, @bundles = pagy(:offset, scope, limit: 25)
      end

      def show
        @items = @bundle.bundle_items.includes(:ingredient, :product_family)
        @invoice_count = @bundle.customer_invoice_bundles.joins(:customer_invoice)
          .where.not(customer_invoices: { status: "void" }).distinct.count(:customer_invoice_id)
        @audits = @bundle.own_and_associated_audits.includes(:user).reorder(created_at: :desc).limit(50)
      end

      def new
        @bundle = Bundle.new(active: true)
        @bundle.bundle_items.build(quantity: 1)
        load_form_data
      end

      def create
        @bundle = Bundle.new(bundle_params.except(:images))
        @bundle.images = new_images if new_images.any?
        if @bundle.save
          redirect_to admin_sales_bundle_path(@bundle), notice: t("sales.bundles.flash.created")
        else
          load_form_data
          render :new, status: :unprocessable_entity
        end
      end

      def edit
        load_form_data
      end

      # Invoices keep their own copy of name, price and products, so editing a
      # bundle only changes what is sold from now on.
      def update
        @bundle.assign_attributes(bundle_params.except(:images))
        # Assigning a has_many_attached replaces it: keep the photos already
        # there and add the new uploads after them (same as a listing).
        @bundle.images = @bundle.ordered_images.map(&:blob) + new_images if new_images.any?
        if @bundle.save
          redirect_to admin_sales_bundle_path(@bundle), notice: t("sales.bundles.flash.updated")
        else
          load_form_data
          render :edit, status: :unprocessable_entity
        end
      end

      def destroy
        if @bundle.destroy
          redirect_to admin_sales_bundles_path, notice: t("sales.bundles.flash.deleted")
        else
          redirect_to admin_sales_bundle_path(@bundle), alert: t("sales.bundles.flash.cannot_delete")
        end
      end

      def remove_image
        @bundle.images.find(params[:attachment_id]).purge_later
        redirect_to edit_admin_sales_bundle_path(@bundle), notice: t("sales.bundles.flash.image_removed")
      end

      private

      def new_images
        @new_images ||= Array(params.dig(:bundle, :images)).compact_blank
      end

      def availability_scope(scope, key)
        today = Date.current
        case key
        when "available" then scope.available_on(today)
        when "scheduled" then scope.active.where("bundles.starts_on > ?", today)
        when "expired" then scope.active.where("bundles.ends_on < ?", today)
        when "inactive" then scope.where(active: false)
        else scope
        end
      end

      def require_bundle_permission
        return if current_user.can?("sales:manage_bundles")

        flash[:alert] = t("flash.access_denied")
        redirect_to admin_root_path
      end

      def set_bundle
        @bundle = Bundle.find(params[:id])
      end

      def load_form_data
        @ingredients = Ingredient.active.stocked.order(:name)
      end

      def bundle_params
        params.require(:bundle).permit(
          :name, :name_ar, :description, :description_ar, :price_pounds, :active, :starts_on, :ends_on,
          :storefront_published, images: [],
          bundle_items_attributes: %i[id target ingredient_id quantity position _destroy]
        )
      end
    end
  end
end
