# frozen_string_literal: true

module Admin
  module Inventory
    # Product families: one product sold in several versions (shades, sizes).
    # Each version is a normal product (Ingredient); the family groups them and
    # says what varies. Reading needs inventory:view, changing the catalog
    # inventory:edit_products, new variants inventory:add_products, and the
    # shared price inventory:edit_prices.
    class ProductFamiliesController < BaseController
      INDEX_SORTS = {
        "name" => "lower(product_families.name)",
        "variants" => "variants_count",
        "created" => "product_families.created_at"
      }.freeze
      STATUSES = %w[active inactive].freeze

      before_action { require_feature!(:variants) }
      before_action :set_family, only: %i[show edit update destroy generate prices]
      before_action -> { authorize_inventory!(:edit_products) }, except: %i[index show prices generate]
      before_action -> { authorize_inventory!(:add_products) }, only: :generate

      def index
        @sort = INDEX_SORTS.key?(params[:sort]) ? params[:sort] : "name"
        @direction = params[:dir] == "desc" ? "desc" : "asc"
        @status = params[:status].presence_in(STATUSES)
        @category_id = params[:category_id].presence
        @query = params[:q].to_s.strip

        scope = ProductFamily.all
        if @query.present?
          like = "%#{ProductFamily.sanitize_sql_like(@query)}%"
          scope = scope.where("product_families.name ILIKE :q OR EXISTS (SELECT 1 FROM ingredients v " \
                              "WHERE v.product_family_id = product_families.id AND v.name ILIKE :q)", q: like)
        end
        scope = scope.where(ingredient_category_id: @category_id) if @category_id
        @status_counts = STATUSES.index_with { |s| scope.where(active: s == "active").count }
        scope = scope.where(active: @status == "active") if @status
        scope = scope
          .select("product_families.*, (SELECT count(*) FROM ingredients v WHERE v.product_family_id = product_families.id) AS variants_count")
          .includes(:ingredient_category, product_options: :product_option_values)
          .order(Arel.sql("#{INDEX_SORTS.fetch(@sort)} #{@direction}, lower(product_families.name) ASC"))
        @pagy, @families = pagy(:offset, scope, limit: 25)
        @stats = variant_stats(@families.map(&:id))
        @categories = IngredientCategory.where(id: ProductFamily.select(:ingredient_category_id)).order(:name)
      end

      def show
        @options = @family.product_options.includes(:product_option_values).to_a
        @variants = @family.variants.includes(:unit_ref, :ingredient_option_values, :ingredient_locations)
          .order(:name).to_a
        @missing = @family.missing_combinations
        @stock = ::Inventory::FamilyStock.new(@family).call
        @template = @family.template_variant
        @presets = OptionPreset.ordered
        @attachable = Ingredient.stocked.where(product_family_id: nil).order(:name).select(:id, :name)
        if @template.nil?
          @categories = IngredientCategory.order(:name)
          @units = Unit.active.ordered
        end
        @audits = @family.own_and_associated_audits.includes(:user).reorder(created_at: :desc).limit(30)
      end

      def new
        @family = ProductFamily.new(active: true)
        load_form_data
      end

      def create
        @family = ProductFamily.new(family_params)
        option_name = params.dig(:product_family, :option_name).to_s.squish
        values = OptionPreset.split_values(params.dig(:product_family, :option_values))

        ProductFamily.transaction do
          @family.save!
          if option_name.present?
            option = @family.product_options.create!(name: option_name)
            option.add_values!(values)
          end
        end
        redirect_to admin_inventory_product_family_path(@family), notice: t("inventory.product_families.flash.created")
      rescue ActiveRecord::RecordInvalid => e
        @family.errors.merge!(e.record.errors) unless e.record == @family
        load_form_data
        render :new, status: :unprocessable_entity
      end

      def edit
        load_form_data
      end

      def update
        if @family.update(family_params)
          redirect_to admin_inventory_product_family_path(@family), notice: t("inventory.product_families.flash.updated")
        else
          load_form_data
          render :edit, status: :unprocessable_entity
        end
      end

      def destroy
        @family.destroy!
        redirect_to admin_inventory_product_families_path, notice: t("inventory.product_families.flash.deleted")
      end

      # "Add variants": new products for the ticked missing combinations.
      def generate
        keys = Array(params[:combinations]).to_set
        combos = @family.missing_combinations.select { |c| keys.include?(ProductFamily.combination_key(c.map(&:id))) }
        if combos.empty?
          return redirect_to admin_inventory_product_family_path(@family, anchor: "add-variants"),
            alert: t("inventory.product_families.flash.nothing_ticked")
        end

        category = IngredientCategory.find_by(id: params[:ingredient_category_id]) if params[:ingredient_category_id].present?
        unit_id = Unit.find_by(id: params[:unit_id])&.id if params[:unit_id].present?
        result = ::Inventory::ProductVariants.generate!(family: @family, combinations: combos,
          price_cents: variant_price_cents, category: category, unit_id: unit_id)
        notice = t("inventory.product_families.flash.generated", count: result.created.size)
        notice += " #{t('inventory.product_families.flash.skipped', names: result.skipped.join(', '))}" if result.skipped.any?
        redirect_to admin_inventory_product_family_path(@family), notice: notice
      rescue ::Inventory::ProductVariants::Error => e
        redirect_to admin_inventory_product_family_path(@family),
          alert: t("inventory.product_families.flash.generate_needs_#{e.message}")
      rescue ActiveRecord::RecordInvalid => e
        redirect_to admin_inventory_product_family_path(@family), alert: e.record.errors.full_messages.to_sentence
      end

      # One selling price for every variant.
      def prices
        authorize_inventory!(:edit_prices)
        ::Inventory::ProductVariants.set_price!(@family, (params[:price_pounds].to_f * 100).round)
        redirect_to admin_inventory_product_family_path(@family), notice: t("inventory.product_families.flash.prices_set")
      end

      private

      def set_family
        @family = ProductFamily.find(params[:id])
      end

      # Someone who may not set prices gets the family's current one.
      def variant_price_cents
        return @family.template_variant&.selling_price_cents.to_i unless inventory_policy.edit_prices?

        (params[:price_pounds].to_f * 100).round
      end

      def family_params
        params.require(:product_family).permit(:name, :ingredient_category_id, :active)
      end

      def load_form_data
        @categories = IngredientCategory.order(:name)
        @presets = OptionPreset.ordered
      end

      # { family_id => { on_hand:, min_price:, max_price: } } for the list.
      def variant_stats(ids)
        return {} if ids.empty?

        Ingredient.where(product_family_id: ids).group(:product_family_id)
          .pluck(:product_family_id, Arel.sql("sum(quantity_on_hand)"), Arel.sql("min(selling_price_cents)"),
            Arel.sql("max(selling_price_cents)"))
          .to_h { |id, on_hand, min, max| [id, { on_hand: on_hand, min_price: min, max_price: max }] }
      end
    end
  end
end
