# frozen_string_literal: true

require "csv"

module Admin
  module Inventory
    class IngredientsController < BaseController
      before_action :set_ingredient,
        only: %i[show edit update destroy adjust adjustments batches sync_cost_from_batches use_rate_change_cost toggle_active]

      SORT_COLUMNS = %w[name count_unit quantity_on_hand status cost_per_unit_cents selling_price_cents stock_value].freeze
      LOW_STOCK_LEVELS = %w[out low no_level].freeze
      SERVICE_CANDIDATE_SORTS = {
        "name" => ->(row) { row.ingredient.name },
        "invoice_lines" => ->(row) { row.invoice_lines },
        "billed" => ->(row) { row.billed_cents },
        "on_hand" => ->(row) { row.ingredient.quantity_on_hand.to_d },
        "count_corrections" => ->(row) { row.count_corrections }
      }.freeze
      LOW_STOCK_SORTS = %w[level name quantity_on_hand reorder_threshold].freeze

      def index
        authorize_inventory_index!

        # Distribution sells these products on invoices, so its list also shows
        # the selling price and flags the products that have none.
        @show_selling_price = Current.company&.distribution? && inventory_policy.view_prices?
        stock_filters = %w[positive negative low out expiring]
        stock_filters += %w[no_price] if @show_selling_price
        @stock_filter = stock_filters.include?(params[:stock]) ? params[:stock] : nil
        @status = %w[active inactive all].include?(params[:status]) ? params[:status] : "active"
        @supplier_id = resolve_supplier_filter(params[:supplier_id])
        @location_id = resolve_location_filter(params[:location_id])
        @sort = SORT_COLUMNS.include?(params[:sort].to_s) ? params[:sort].to_s : "name"
        @sort = "name" if @sort == "selling_price_cents" && !@show_selling_price
        @sort = "name" if %w[cost_per_unit_cents stock_value].include?(@sort) && !inventory_policy.view_costs?
        @direction = params[:dir].to_s == "desc" ? "desc" : "asc"
        @q = Ingredient.ransack(params[:q])
        filtered = filtered_scope
        # The cost column lists every unit, count unit first, so the alternate
        # units and the count unit are eager-loaded with their unit records —
        # a few queries for the whole page rather than a few per row.
        @ingredients = apply_sort(apply_stock_filter(
          filtered.includes(:ingredient_category, :unit_ref, :count_unit_ref, :expense_category, ingredient_units: :unit_ref)
        ))

        respond_to do |format|
          format.html do
            @suppliers = Supplier.active.order(:name)
            # How many vendors each listed item has, for its "choose main vendor" link.
            @vendor_counts = @supplier_id == "no_main" ? SupplierIngredient.where(ingredient_id: @ingredients.map(&:id)).group(:ingredient_id).count : {}
            @filtered = @stock_filter.present? || params[:q].present? || @status != "active" ||
              @supplier_id.present? || @location_id.present?
            # Each stock chip counts the rows it would list if clicked, so the
            # counts follow every other filter on the page.
            @stock_counts = {
              all: filtered.count,
              positive: filtered.stocked.above_zero.count,
              negative: filtered.stocked.below_zero.count,
              low: filtered.stocked.below_reorder.count,
              out: filtered.stocked.out_of_stock.count,
              expiring: filtered.stocked.expiring_soon.count
            }
            @stock_counts[:no_price] = filtered.stocked.without_selling_price.count if @show_selling_price
            @accessible_locations = Location.active.ordered
              .where(id: current_user.accessible_location_ids)
          end
          format.csv do
            send_data stock_by_location_csv(@ingredients),
              filename: "ingredient-stock-by-location-#{Date.current}.csv",
              type: "text/csv; charset=utf-8"
          end
        end
      end

      # The page is a shell (header, stat cards) around one Turbo frame that
      # holds the active tab — the same pattern as the supplier page. Overview
      # (branch stock + chart) is what people open the page for, so it renders
      # inline with the shell; every other tab lazy-loads into the frame from
      # the same URL (?tab=). Links inside the frame swap only the frame, so the
      # scroll position stays put, and advance the URL so a reload lands on the
      # same tab. A fresh visit always opens on Overview — no tab memory.
      TABS = %w[overview movements batches purchases recipes suppliers units history].freeze
      TAB_FRAME = "ingredient_tab"
      MOVEMENT_FILTER_PARAMS = %w[location_id adjustment_type start_date end_date group page].freeze
      BATCH_FILTER_PARAMS = %w[location_id supplier_id show_empty page].freeze
      HISTORY_VIEWS = %w[edits quantities].freeze
      # A stock level moving and nothing else, which every sale causes.
      QUANTITY_ONLY_AUDIT_SQL = <<~SQL.squish.freeze
        (audits.auditable_type = 'IngredientLocation' AND audits.action = 'update'
          AND audits.audited_changes - 'quantity_on_hand' = '{}'::jsonb)
      SQL

      def show
        authorize_inventory!(:show)
        # Purchases is invoice prices throughout.
        @tabs = inventory_policy.view_costs? ? TABS : TABS - %w[purchases]
        @tab = @tabs.include?(params[:tab]) ? params[:tab] : @tabs.first
        # Both the shell and the tabs use the location list (adjust-stock modal,
        # branch stock, chart filter).
        load_branch_stock
        load_tab_counts

        if turbo_frame_request_id == TAB_FRAME
          send(:"load_#{@tab}_tab")
          # The admin layout is set explicitly, which overrides turbo-rails'
          # automatic frame layout.
          render "tab", layout: "turbo_rails/frame"
        elsif @tab == "overview"
          load_overview_tab
        end
      end

      # Full, paginated adjustment ledger for one ingredient, filterable by
      # location and date range (the recent-adjustments panel on #show is capped
      # at 50 — this is the "view all" drill-down).
      # The full adjustment ledger now lives in the Movements tab of the
      # ingredient page; this URL keeps old links and bookmarks working (filters
      # carried across) and still serves the CSV export.
      def adjustments
        authorize_inventory!(:show)

        respond_to do |format|
          format.html do
            redirect_to admin_inventory_ingredient_path(@ingredient,
              { tab: "movements" }.merge(request.query_parameters.slice(*MOVEMENT_FILTER_PARAMS)))
          end
          format.csv do
            name = @ingredient.code.to_s.parameterize.presence || "ingredient"
            send_data adjustments_csv(adjustments_scope),
              filename: "adjustments-#{name}-#{Date.current}.csv",
              type: "text/csv; charset=utf-8"
          end
        end
      end

      # Same as #adjustments: the full batch list is the Batches tab now.
      def batches
        authorize_inventory!(:show)

        respond_to do |format|
          format.html do
            redirect_to admin_inventory_ingredient_path(@ingredient,
              { tab: "batches" }.merge(request.query_parameters.slice(*BATCH_FILTER_PARAMS)))
          end
          format.csv do
            name = @ingredient.code.to_s.parameterize.presence || "ingredient"
            send_data batches_csv(batches_scope),
              filename: "batches-#{name}-#{Date.current}.csv",
              type: "text/csv; charset=utf-8"
          end
        end
      end

      def new
        @ingredient = Ingredient.new
        authorize_inventory!(:add_products)
        load_form_data
      end

      def create
        authorize_inventory!(:add_products)
        @ingredient = Ingredient.new(ingredient_params)
        load_form_data

        if @ingredient.stocked? && stock_location_required? && stock_location.blank?
          @ingredient.errors.add(:base, t("inventory.ingredients.form.stock_location_required"))
          return render :new, status: :unprocessable_entity
        end

        ActiveRecord::Base.transaction do
          @ingredient.save!
          assign_initial_stock_location!(@ingredient, stock_location) if stock_location && @ingredient.stocked?
          assign_initial_supplier!(@ingredient)
        end

        redirect_to admin_inventory_ingredient_path(@ingredient), notice: t("flash.ingredient.created")
      rescue ActiveRecord::RecordInvalid
        render :new, status: :unprocessable_entity
      end

      def edit
        authorize_inventory!(:open_product_form)
        load_form_data
        load_supplier_links_data
      end

      def update
        authorize_inventory!(:open_product_form)
        if update_ingredient(ingredient_params)
          redirect_to admin_inventory_ingredient_path(@ingredient), notice: t("flash.ingredient.updated")
        else
          load_form_data
          load_supplier_links_data
          render :edit, status: :unprocessable_entity
        end
      end

      # The Active switch on the show page: flips the flag without opening the form.
      def toggle_active
        authorize_inventory!(:edit_products)
        if @ingredient.update(active: !@ingredient.active?)
          key = @ingredient.active? ? "activated" : "deactivated"
          redirect_to admin_inventory_ingredient_path(@ingredient), notice: t("flash.ingredient.#{key}", name: @ingredient.name)
        else
          redirect_to admin_inventory_ingredient_path(@ingredient),
                      alert: @ingredient.errors.full_messages.to_sentence
        end
      end

      def destroy
        authorize_inventory!(:delete_products)
        if @ingredient.destroy
          redirect_to admin_inventory_ingredients_path, notice: t("flash.ingredient.removed")
        else
          redirect_to admin_inventory_ingredient_path(@ingredient), alert: @ingredient.errors.full_messages.to_sentence
        end
      end

      def adjust
        authorize_inventory!(:adjust)
        # A location is mandatory: stock lives at a location, and it's what lets
        # the adjustment maintain that location's FIFO batch ledger.
        location = Location.find_by(id: params[:location_id])
        if location.blank?
          redirect_to admin_inventory_ingredient_path(@ingredient),
            alert: t("inventory.ingredients.show.location_required")
          return
        end
        unless @ingredient.can_access_location?(location)
          redirect_to admin_inventory_ingredient_path(@ingredient),
            alert: t("inventory.ingredients.show.location_not_allowed")
          return
        end

        # The delta may be entered in an alternate unit; store it in the base unit
        # and keep the entered unit for display.
        delta = @ingredient.to_base(BigDecimal(params[:quantity_delta].to_s), params[:unit])
        previous_on_hand = ::Inventory::LowStockAlert.on_hand_of(@ingredient)
        StockAdjustment.create!(
          ingredient: @ingredient,
          user: current_user,
          location: location,
          quantity_delta: delta,
          unit: params[:unit].presence,
          adjustment_type: params[:adjustment_type],
          reason_notes: params[:reason_notes],
          maintain_batches: true
        )
        ::Inventory::LowStockAlert.after_drop(@ingredient.reload, previous_on_hand)
        redirect_to admin_inventory_ingredient_path(@ingredient), notice: t("flash.ingredient.adjusted")
      rescue ActiveRecord::RecordInvalid => e
        redirect_to admin_inventory_ingredient_path(@ingredient), alert: e.record.errors.full_messages.to_sentence
      end

      # The "setup issues" link on the list (unit setup + conversion review). Both
      # checks walk every ingredient's units, which is the heaviest work the list
      # had, so the list loads it afterwards in a lazy frame instead of making
      # the table wait for a warning.
      def setup_issues
        authorize_inventory_index!

        @status = %w[active inactive all].include?(params[:status]) ? params[:status] : "active"
        @conversion_check_count = conversion_check_count
        @units_setup_needed = ::Inventory::UnitsSetupProposal.new(
          ingredients: Ingredient.includes(:unit_ref, :count_unit_ref, ingredient_units: :unit_ref)
        ).needed_count
        @no_main_vendor_count = no_main_vendor_count
        # The list covers active ingredients, on a page that needs view_costs.
        @costs_to_correct_count = ::Inventory::RateChangeCost.pending.size if @status != "inactive" && inventory_policy.view_costs?
        render partial: "setup_issues", layout: false
      end

      # Stock items that look like vendor-billed services, for a person to
      # convert one by one from the edit page (Inventory::ServiceCandidates).
      def service_candidates
        authorize_inventory!(:edit_products)
        @tab = params[:tab] == "services" ? "services" : "review"
        @sort = SERVICE_CANDIDATE_SORTS.key?(params[:sort].to_s) ? params[:sort].to_s : "billed"
        @sort = "name" if @sort == "billed" && !inventory_policy.view_costs?
        @direction = %w[asc desc].include?(params[:dir]) ? params[:dir] : "desc"
        # The rows come by name, which stays the order within equal figures.
        @rows = ::Inventory::ServiceCandidates.new.call.sort_by.with_index do |row, index|
          [SERVICE_CANDIDATE_SORTS[@sort].call(row), @direction == "asc" ? index : -index]
        end
        @rows.reverse! if @direction == "desc"
        @services = Ingredient.services.includes(:ingredient_category, :expense_category).order(:name)
      end

      def low_stock
        authorize_inventory_index!
        @level = LOW_STOCK_LEVELS.include?(params[:level]) ? params[:level] : nil
        @sort = LOW_STOCK_SORTS.include?(params[:sort].to_s) ? params[:sort].to_s : "level"
        @direction = params[:dir].to_s == "desc" ? "desc" : "asc"
        @q = Ingredient.ransack(params[:q])

        base = Ingredient.active.stocked.low_stock.merge(@q.result)
        # Each level chip counts its own rows within the search and category.
        @level_counts = { all: base.count }
        LOW_STOCK_LEVELS.each { |level| @level_counts[level.to_sym] = low_stock_level_scope(base, level).count }

        scope = @level ? low_stock_level_scope(base, @level) : base
        scope = low_stock_sort(scope.includes(:ingredient_category, :unit_ref, ingredient_units: :unit_ref))
        @pagy, @ingredients = pagy(:offset, scope, limit: 50)
        @categories = IngredientCategory.ordered
        render :low_stock
      end

      # Hand the cost of a manufactured item over to
      # Inventory::SyncManufacturedCostService and sync it now. Also the way back
      # for an item whose cost was taken over by hand: marking it derived again
      # puts the nightly sweep back in charge.
      def sync_cost_from_batches
        authorize_inventory!(:edit_costs)
        return_to = safe_return_to || admin_inventory_ingredient_path(@ingredient)

        unless @ingredient.output_manufacturing_templates.exists?
          redirect_to return_to, alert: t("inventory.ingredients.cost_derive.not_manufactured")
          return
        end
        # Manufacturing runs move the running average once the company has
        # switched to it; there is no batch sync to hand the cost to.
        if Current.company.ingredient_cost_from_average?
          redirect_to return_to, alert: t("inventory.ingredients.cost_derive.running_average")
          return
        end

        previous_cents = @ingredient.cost_per_unit_cents.to_d
        @ingredient.update!(cost_source: "derived")
        result = ::Inventory::SyncManufacturedCostService.call(ingredient: @ingredient)

        case result.skipped_reason
        when :no_batches
          redirect_to return_to, alert: t("inventory.ingredients.cost_derive.no_batches")
        when :unchanged
          redirect_to return_to, notice: t("inventory.ingredients.cost_derive.unchanged")
        else
          redirect_to return_to,
            notice: t("inventory.ingredients.cost_derive.applied",
              from: helpers.format_money(previous_cents),
              to: helpers.format_money(result.new_cents))
        end
      end

      # A unit's rate was corrected: take the cost the last invoice gives at the
      # new rate (Inventory::RateChangeCost).
      def use_rate_change_cost
        authorize_inventory!(:edit_costs)
        applied = ::Inventory::RateChangeCost.apply!(@ingredient)
        # From the batch price check's list: back into its Turbo Frame, which
        # shows the result itself (a flash outside it would not render).
        if params[:back] == "price_check"
          redirect_to admin_inventory_batch_price_checks_path(
            params.permit(:location_id, :kind).to_h.merge(corrected_ingredient_id: @ingredient.id)
          )
        elsif applied
          redirect_to admin_inventory_ingredient_path(@ingredient),
            notice: t("inventory.ingredients.rate_change_cost.applied",
              from: helpers.format_money(applied.from_cents), to: helpers.format_money(applied.to_cents))
        else
          redirect_to admin_inventory_ingredient_path(@ingredient), alert: t("inventory.ingredients.rate_change_cost.nothing")
        end
      end

      private

      # Allow a caller to pass ?return_to= so we redirect back to their page
      # (e.g. the valuation report) rather than the ingredient show page.
      # Only same-host paths are accepted to prevent open redirects.
      def safe_return_to
        url = params[:return_to].presence
        return nil if url.blank?

        uri = URI.parse(url)
        # Reject absolute URLs pointing at a different host; allow plain paths.
        return nil if uri.host.present? && uri.host != request.host

        url
      rescue URI::InvalidURIError
        nil
      end

      # How many alternate-unit rates the conversion review disagrees with, for
      # the pointer to that page. The rows are filtered in Ruby off one load
      # rather than queried per status, and every row in the company is passed
      # as peers so the "other ingredients convert this pair differently" check
      # still sees them all.
      # The same rows the "no main vendor" filter lists under this status.
      def no_main_vendor_count
        scope = Ingredient.without_main_vendor
        scope = scope.where(active: @status == "active") unless @status == "all"
        scope.count
      end

      def conversion_check_count
        peers = IngredientUnit.of_stocked_items.includes(:unit_ref, ingredient: :unit_ref).to_a
        rows = case @status
        when "active" then peers.select { |iu| iu.ingredient&.active? }
        when "inactive" then peers.reject { |iu| iu.ingredient&.active? }
        else peers
        end
        ::Inventory::UnitConversionReview.new(rows, peers: peers).checks.size
      end

      def set_ingredient
        @ingredient = Ingredient.find(params[:id])
      end

      # A stock → service switch goes through Inventory::ConvertToServiceItem,
      # which writes off the remaining balance; everything else is a plain
      # update. Both happen together or not at all.
      def update_ingredient(attrs)
        to_service = attrs[:item_type] == "service" && @ingredient.stocked?
        return @ingredient.update(attrs) unless to_service

        category = ExpenseCategory.find_by(id: attrs[:expense_category_id])
        saved = false
        Ingredient.transaction do
          raise ActiveRecord::Rollback unless @ingredient.update(attrs.except(:item_type, :expense_category_id))

          if category.nil?
            @ingredient.errors.add(:expense_category_id, :blank)
            raise ActiveRecord::Rollback
          end
          ::Inventory::ConvertToServiceItem.call!(ingredient: @ingredient, user: current_user, expense_category: category)
          saved = true
        rescue ::Inventory::ConvertToServiceItem::Error => e
          @ingredient.errors.add(:item_type, e.message)
          raise ActiveRecord::Rollback
        end
        # A rolled-back conversion leaves the form showing what was asked for.
        @ingredient.assign_attributes(item_type: "service", expense_category_id: attrs[:expense_category_id]) unless saved
        saved
      end

      def load_form_data
        @categories = IngredientCategory.active.ordered
        @expense_categories = ExpenseCategory.ordered
        return unless @ingredient&.new_record?

        load_stock_locations
        load_supplier_assignment
      end

      # The new-ingredient form carries an optional supplier section so a vendor
      # can be linked in the same step; these are its options and its re-render
      # values after a failed save.
      def load_supplier_assignment
        @available_suppliers = Supplier.active.order(:name)
        @supplier_link_values =
          if params[:supplier_ingredient].present? && inventory_policy.manage_settings?
            fields = %i[supplier_id preferred vendor_product_name vendor_sku]
            fields << :price_dollars if inventory_policy.edit_costs?
            params.require(:supplier_ingredient).permit(*fields).to_h
          else
            {}.with_indifferent_access
          end
      end

      def load_stock_locations
        central_kitchens = Location.active.central_kitchens.ordered.to_a
        branches = Location.active.branches.ordered.to_a
        @stock_locations = central_kitchens + branches
        @default_stock_location = central_kitchens.first || @stock_locations.first
        @selected_stock_location_id = params[:stock_location_id].presence || @default_stock_location&.id
      end

      def stock_location
        return @stock_location if defined?(@stock_location)

        @stock_location = Location.active.find_by(id: params[:stock_location_id])
      end

      def stock_location_required?
        @stock_locations&.any?
      end

      def assign_initial_stock_location!(ingredient, location)
        ingredient.ingredient_locations.create!(
          location: location,
          quantity_on_hand: ingredient.quantity_on_hand,
          reorder_threshold: ingredient.reorder_threshold,
          max_quantity: ingredient.max_quantity
        )
      end

      # Blank supplier means "none for now" — suppliers stay editable on the
      # ingredient page afterwards. Price falls back to the cost per unit that
      # was typed on the same form, which is what the edit page prefills too.
      def assign_initial_supplier!(ingredient)
        supplier_id = @supplier_link_values[:supplier_id].presence
        return if supplier_id.blank?
        return unless Supplier.active.exists?(id: supplier_id)

        price_dollars = @supplier_link_values[:price_dollars].presence
        ingredient.supplier_ingredients.create!(
          supplier_id: supplier_id,
          price_cents: price_dollars ? ::Inventory::UnitCost.round(price_dollars.to_d * 100) : ingredient.cost_per_unit_cents,
          preferred: ActiveModel::Type::Boolean.new.cast(@supplier_link_values[:preferred]),
          vendor_product_name: @supplier_link_values[:vendor_product_name].presence,
          vendor_sku: @supplier_link_values[:vendor_sku].presence
        )
      end

      # The list's filters except the stock chip: what the chips count within.
      def filtered_scope
        scope = @q.result
        scope = scope.active if @status == "active"
        scope = scope.where(active: false) if @status == "inactive"
        apply_location_filter(apply_supplier_filter(scope))
      end

      def apply_stock_filter(scope)
        # A service item has no stock, so it is never low, out or expiring.
        case @stock_filter
        when "positive" then scope.stocked.above_zero
        when "negative" then scope.stocked.below_zero
        when "low" then scope.stocked.below_reorder
        when "out" then scope.stocked.out_of_stock
        when "expiring" then scope.stocked.expiring_soon.includes(:stock_batches)
        when "no_price" then scope.stocked.without_selling_price
        else scope
        end
      end

      # Blank = all; "none" = no supplier_ingredients; "no_main" =
      # nobody is the main vendor; otherwise a specific active supplier.
      def resolve_supplier_filter(raw)
        value = raw.to_s.presence
        return if value.blank?
        return value if %w[none no_main].include?(value)

        Supplier.active.find_by(id: value)&.id
      end

      def apply_supplier_filter(scope)
        case @supplier_id
        when "none"
          scope.where.missing(:supplier_ingredients)
        when "no_main"
          scope.merge(Ingredient.without_main_vendor)
        when nil
          scope
        else
          scope.where(id: SupplierIngredient.where(supplier_id: @supplier_id).select(:ingredient_id))
        end
      end

      # Blank = every ingredient. A chosen location keeps ingredients that are
      # company-wide plus those explicitly scoped to that location — the same
      # rule as Ingredient#can_access_location?.
      def resolve_location_filter(raw)
        id = raw.to_s.presence
        return if id.blank?

        Location.active.where(id: current_user.accessible_location_ids).find_by(id: id)&.id
      end

      def apply_location_filter(scope)
        return scope if @location_id.blank?

        scoped_here = IngredientLocationAccess.where(location_id: @location_id).select(:ingredient_id)
        scope.where(all_locations: true).or(scope.where(id: scoped_here))
      end

      # Low-stock levels never overlap: an item with no reorder level set is
      # neither "out" nor "low" — nobody has said how much of it to keep.
      def low_stock_level_scope(scope, level)
        case level
        when "out" then scope.where("ingredients.reorder_threshold > 0 AND ingredients.quantity_on_hand <= 0")
        when "low" then scope.where("ingredients.reorder_threshold > 0 AND ingredients.quantity_on_hand > 0")
        when "no_level" then scope.where(reorder_threshold: 0)
        end
      end

      def low_stock_sort(scope)
        dir = @direction == "desc" ? "DESC" : "ASC"
        case @sort
        when "name" then scope.order(Arel.sql("ingredients.name #{dir}"))
        when "quantity_on_hand" then scope.order(Arel.sql("ingredients.quantity_on_hand #{dir}, ingredients.name ASC"))
        when "reorder_threshold" then scope.order(Arel.sql("ingredients.reorder_threshold #{dir}, ingredients.name ASC"))
        else
          # Most urgent first: out, then low (emptiest share of its level
          # first), then the items with no reorder level.
          rank = "CASE WHEN ingredients.reorder_threshold = 0 THEN 2 WHEN ingredients.quantity_on_hand <= 0 THEN 0 ELSE 1 END"
          share = "CASE WHEN ingredients.reorder_threshold > 0 THEN ingredients.quantity_on_hand / ingredients.reorder_threshold ELSE 0 END"
          scope.order(Arel.sql("#{rank} #{dir}, #{share} #{dir}, ingredients.name ASC"))
        end
      end

      def apply_sort(scope)
        dir_sql = @direction == "desc" ? "DESC" : "ASC"
        case @sort
        when "count_unit"
          # Blank count unit means the main unit (Ingredient#default_count_unit).
          # Services have none (shown as a dash), so they go last both ways.
          scope.order(Arel.sql(<<~SQL.squish))
            (ingredients.item_type = 'service') ASC,
            (SELECT LOWER(count_units.name) FROM units count_units
             WHERE count_units.id = COALESCE(ingredients.count_unit_id, ingredients.unit_id)) #{dir_sql},
            LOWER(ingredients.name) ASC
          SQL
        when "quantity_on_hand"
          # Services hold no stock, so here and under status they go last both ways.
          scope.order(Arel.sql("(ingredients.item_type = 'service') ASC, ingredients.quantity_on_hand #{dir_sql}"))
        when "cost_per_unit_cents"
          scope.order(cost_per_unit_cents: @direction.to_sym)
        when "selling_price_cents"
          scope.order(selling_price_cents: @direction.to_sym, name: :asc)
        when "stock_value"
          scope.order(Arel.sql("(ingredients.quantity_on_hand * ingredients.cost_per_unit_cents) #{dir_sql}"))
        when "status"
          scope.order(Arel.sql(<<~SQL.squish))
            (ingredients.item_type = 'service') ASC,
            CASE
              WHEN ingredients.quantity_on_hand <= 0 THEN 0
              WHEN ingredients.quantity_on_hand <= ingredients.reorder_threshold THEN 1
              WHEN ingredients.quantity_on_hand <= ingredients.reorder_threshold * 1.2 THEN 2
              ELSE 3
            END #{dir_sql},
            LOWER(ingredients.name) ASC
          SQL
        else
          scope.order(Arel.sql("LOWER(ingredients.name) #{dir_sql}"))
        end
      end

      # One row per ingredient, one quantity column per active location, plus the
      # canonical company-wide total. A leading BOM keeps Excel happy with UTF-8
      # (Arabic names, currency) — same approach as the vendor-invoice export.
      def stock_by_location_csv(ingredients)
        ingredients = ingredients.to_a
        locations = Location.active.central_kitchens.ordered.to_a +
                    Location.active.branches.ordered.to_a
        quantities = IngredientLocation
          .where(ingredient_id: ingredients.map(&:id))
          .each_with_object({}) do |il, memo|
            memo[[il.ingredient_id, il.location_id]] = il.quantity_on_hand
          end
        status_labels = { out: "Out of stock", low: "Low", near: "Near low", ok: "OK" }
        # A service has no stock figures: blank cells, not zeros.
        service_stock_cells = [*locations.map { nil }, nil, nil, "Service"]

        body = CSV.generate do |csv|
          csv << ["Code", "Name", "Category", "Unit", *locations.map(&:name),
                  "Total on-hand", "Reorder threshold", "Status"]
          ingredients.each do |ing|
            csv << [
              ing.code,
              ing.name,
              ing.ingredient_category&.name,
              ing.unit,
              *(ing.service? ? service_stock_cells : [
                *locations.map { |loc| quantities[[ing.id, loc.id]] || 0 },
                ing.quantity_on_hand, ing.reorder_threshold, status_labels[ing.stock_status]
              ])
            ]
          end
        end
        "﻿#{body}"
      end

      # Full filtered adjustment ledger as CSV (honours the location/date filters,
      # ignores pagination). Quantities are the signed base-unit delta so rows for
      # one ingredient are directly summable. BOM keeps Excel UTF-8-happy.
      def adjustments_csv(scope)
        base_unit = @ingredient.unit
        body = CSV.generate do |csv|
          csv << ["Time", "Location", "Type", "Quantity", "Unit", "User", "Reason"]
          scope.each do |adj|
            csv << [
              adj.created_at.strftime("%Y-%m-%d %H:%M"),
              adj.location&.name,
              helpers.inventory_adjustment_type_label(adj.adjustment_type),
              adj.quantity_delta,
              base_unit,
              adj.user&.name,
              adj.reason_notes
            ]
          end
        end
        "﻿#{body}"
      end

      def batches_csv(scope)
        body = CSV.generate do |csv|
          csv << ["Received on", "Location", "Supplier", "Source", "Remaining", "Unit", "Expires on", "Expired?"]
          batches = scope.to_a
          sources = ::Inventory::BatchSources.for(batches)
          batches.each do |batch|
            csv << [
              batch.received_on&.strftime("%Y-%m-%d"),
              batch.location&.name,
              batch.supplier&.name,
              helpers.stock_batch_source_text(sources.fetch(batch.id)),
              batch.quantity_remaining,
              @ingredient.unit,
              batch.expires_on&.strftime("%Y-%m-%d"),
              batch.expired? ? "Yes" : "No"
            ]
          end
        end
        "﻿#{body}"
      end

      def load_supplier_links_data
        @supplier_links = @ingredient.supplier_ingredients.includes(:supplier).order("suppliers.name")
        @available_suppliers = Supplier.active.where.not(id: @ingredient.supplier_ids).order(:name)
      end

      def load_branch_stock
        central_kitchens = Location.active.central_kitchens.ordered.to_a
        branches = Location.active.branches.ordered.to_a
        # Scoped to the locations this ingredient is actually allowed at — an
        # ingredient restricted away from a branch has nothing to adjust,
        # count, or view stock for there.
        @stock_locations = (central_kitchens + branches).select { |loc| @ingredient.can_access_location?(loc) }
        @ingredient_locations_by_location_id = @ingredient.ingredient_locations
          .where(location_id: @stock_locations.map(&:id))
          .index_by(&:location_id)
        load_disallowed_location_balances
      end

      # Stock sitting at a location this ingredient isn't (or is no longer)
      # scoped to — typically left behind after someone restricted the
      # ingredient's locations post-hoc, while stock had already moved
      # somewhere else. The number is real, it's just parked somewhere the
      # ingredient isn't supposed to be used, so it's flagged rather than
      # hidden: only a human can decide whether to transfer it out, adjust it
      # away, or re-allow the location.
      def load_disallowed_location_balances
        @disallowed_location_balances = @ingredient.ingredient_locations
          .includes(:location)
          .where.not(location_id: @stock_locations.map(&:id))
          .where.not(quantity_on_hand: 0)
          .to_a
      end

      def load_shell_stats
        # Manufactured items cost out from their own batches rather than an
        # invoice; the preview lets a hand-kept cost be shown against what the
        # batches actually say.
        @manufactured = @ingredient.output_manufacturing_templates.exists?
        @batch_cost_cents = ::Inventory::SyncManufacturedCostService.preview(ingredient: @ingredient) if @manufactured
      end

      # Small counts shown next to the tab names, so a tab's emptiness is
      # visible without opening it.
      def load_tab_counts
        @tab_counts = {
          "batches" => @ingredient.stock_batches.with_stock.count,
          "purchases" => purchase_lines.count,
          # "Used in": every place that consumes or produces it.
          "recipes" => ingredient_usage_count,
          "suppliers" => @ingredient.supplier_ingredients.count
        }
      end

      # The stat cards live on Overview only, so their figures load with it.
      def load_overview_tab
        load_shell_stats
        @rate_change_cost = ::Inventory::RateChangeCost.offer(@ingredient) if inventory_policy.edit_costs?
        load_balance_history_chart
      end

      # The full, filterable, paged ledger (what used to be the separate
      # adjustments page).
      def load_movements_tab
        @pagy, @adjustments = pagy(:offset, adjustments_scope, limit: 50)
        @locations = filter_locations
        # Switcher: active ingredients, plus this one when it is inactive so
        # the picker still shows its name.
        @switch_ingredients = Ingredient.where(active: true).or(Ingredient.where(id: @ingredient.id))
                                        .order(:name).select(:id, :name)
      end

      def load_batches_tab
        @pagy, @batches = pagy(:offset, batches_scope, limit: 50)
        @batch_sources = ::Inventory::BatchSources.for(@batches)
        @locations = filter_locations
        @suppliers = Supplier.active.order(:name)
      end

      # Every posted invoice line for this ingredient. Void invoices stay listed
      # (greyed) so the history is complete, but are left out of the totals.
      def load_purchases_tab
        scope = purchases_scope
        @pagy, @purchase_lines = pagy(:offset, scope, limit: 50)
        counted = scope.where.not(vendor_invoices: { payment_status: "void" }).to_a
        @purchased_quantity = counted.sum(&:base_quantity)
        @purchased_cents = counted.sum(&:line_total_cents)
        @average_costs = average_costs_per_unit(@purchased_cents, @purchased_quantity)
        @chart_unit = @ingredient.default_count_unit
        @price_series = price_series(counted, @ingredient.base_units_per(@chart_unit) || 1)
        @locations = filter_locations
        @suppliers = Supplier.active.order(:name)
      end

      def filter_locations
        Location.active.central_kitchens.ordered.to_a + Location.active.branches.ordered.to_a
      end

      # Filters shared by the Movements tab and the CSV export. A malformed date
      # is dropped (and flagged for the tab to say so) rather than erroring.
      def adjustments_scope
        @location_id = params[:location_id].presence
        # Only known types; anything else is ignored rather than matching nothing.
        @adjustment_type = params[:adjustment_type].presence.then { |t| t if ::StockAdjustment::ADJUSTMENT_TYPES.include?(t) }
        @start_date = filter_date(:start_date)
        @end_date = filter_date(:end_date)

        scope = @ingredient.stock_adjustments
          .includes(:user, :unit_ref, :location, :stock_transfer, :vendor_credit_note, :source, stock_batch: { vendor_invoice_line: :vendor_invoice })
          .order(created_at: :desc)
        scope = scope.where(location_id: @location_id) if @location_id
        scope = scope.where(adjustment_type: @adjustment_type) if @adjustment_type
        scope = scope.where(stock_adjustments: { created_at: @start_date.beginning_of_day.. }) if @start_date
        scope = scope.where(stock_adjustments: { created_at: ..@end_date.end_of_day }) if @end_date
        scope
      end

      def batches_scope
        @location_id = params[:location_id].presence
        @show_empty = params[:show_empty] == "1"
        @supplier_id = params[:supplier_id].presence

        scope = @ingredient.stock_batches.includes(:supplier, :location, vendor_invoice_line: :vendor_invoice).fifo_order
        scope = scope.where(location_id: @location_id) if @location_id
        scope = scope.where(supplier_id: @supplier_id) if @supplier_id
        scope = scope.with_stock unless @show_empty
        scope
      end

      def purchase_lines
        ::VendorInvoiceLine.where(ingredient_id: @ingredient.id).joins(:vendor_invoice).merge(::VendorInvoice.posted)
      end

      # The average purchase cost in every unit of the ingredient, from the
      # largest unit down to the main unit (dearest first).
      def average_costs_per_unit(cents, quantity)
        return [] unless quantity.positive?

        @ingredient.unit_costs(cents.to_d / quantity)
      end

      # One line per supplier: the price per count unit (the unit staff buy and
      # count in, not the small main unit) on each invoice date. Two receipts
      # from the same supplier on one day are averaged by quantity.
      def price_series(lines, units_per_chart_unit)
        lines.group_by { |line| line.vendor_invoice.supplier.name }.sort.map do |supplier, supplier_lines|
          points = supplier_lines.group_by { |line| line.vendor_invoice.invoice_date }.sort.to_h do |date, day_lines|
            quantity = day_lines.sum(&:base_quantity)
            [date.to_s, quantity.zero? ? nil : (day_lines.sum(&:line_total_cents) * units_per_chart_unit.to_d / quantity / 100).round(2).to_f]
          end
          { name: supplier, data: points.compact }
        end
      end

      # A line's quantity in the ingredient's main unit, so lines bought in
      # different units sort together (a unit the ingredient no longer has
      # counts as the main unit, as base_quantity does).
      PURCHASE_BASE_QUANTITY_SQL = "vendor_invoice_lines.quantity * COALESCE((SELECT iu.base_units_per_unit " \
        "FROM ingredient_units iu WHERE iu.ingredient_id = vendor_invoice_lines.ingredient_id " \
        "AND iu.unit_id = vendor_invoice_lines.unit_id LIMIT 1), 1)"

      # Purchases tab sort keys. Unit price sorts by price per main unit, the
      # only figure comparable across lines bought in different units.
      PURCHASE_SORTS = {
        "date" => "vendor_invoices.invoice_date",
        "invoice" => "vendor_invoices.invoice_number",
        "supplier" => "(SELECT s.name FROM suppliers s WHERE s.id = vendor_invoices.supplier_id)",
        "location" => "(SELECT l.name FROM locations l WHERE l.id = vendor_invoices.location_id)",
        "quantity" => PURCHASE_BASE_QUANTITY_SQL,
        "unit_price" => "vendor_invoice_lines.line_total_cents / NULLIF(#{PURCHASE_BASE_QUANTITY_SQL}, 0)",
        "total" => "vendor_invoice_lines.line_total_cents"
      }.freeze

      def purchases_scope
        @location_id = params[:location_id].presence
        @supplier_id = params[:supplier_id].presence
        @start_date = filter_date(:start_date)
        @end_date = filter_date(:end_date)

        @purchases_sort = PURCHASE_SORTS.key?(params[:sort]) ? params[:sort] : "date"
        @purchases_direction = params[:dir] == "asc" ? "asc" : "desc"

        scope = purchase_lines
          .includes(:unit_ref, ingredient: { ingredient_units: :unit_ref }, vendor_invoice: %i[supplier location])
          .order(Arel.sql("#{PURCHASE_SORTS.fetch(@purchases_sort)} #{@purchases_direction} NULLS LAST, " \
                          "vendor_invoices.invoice_date DESC, vendor_invoices.created_at DESC, vendor_invoice_lines.position"))
        scope = scope.where(vendor_invoices: { location_id: @location_id }) if @location_id
        scope = scope.where(vendor_invoices: { supplier_id: @supplier_id }) if @supplier_id
        scope = scope.where(vendor_invoices: { invoice_date: @start_date.. }) if @start_date
        scope = scope.where(vendor_invoices: { invoice_date: ..@end_date }) if @end_date
        scope
      end

      def filter_date(key)
        params[key].presence&.to_date
      rescue Date::Error, ArgumentError
        @invalid_dates = true
        nil
      end

      # "Used in": everything that consumes this ingredient (menu item,
      # modifier and combination recipes, manufacturing inputs) plus the
      # templates that produce it. Only menu item recipes are edited here; the
      # rest link to their own pages.
      def load_recipes_tab
        @recipes = @ingredient.recipes.includes(:menu_item, :unit_ref)
        @modifier_recipes = ::ModifierRecipe.where(ingredient_id: @ingredient.id)
          .includes(:unit_ref, modifier: :modifier_group)
        @combination_lines = ::CombinationRecipeLine.where(ingredient_id: @ingredient.id)
          .includes(:unit_ref, combination_recipe: :menu_item)
        @combination_modifiers = ::Modifier.where(id: @combination_lines.flat_map { |l| l.combination_recipe.modifier_ids })
          .index_by(&:id)
        @template_inputs = @ingredient.manufacturing_template_lines.includes(:unit_ref, :manufacturing_template)
        @template_outputs = @ingredient.output_manufacturing_templates.includes(:yield_unit_ref).ordered
      end

      def ingredient_usage_count
        @ingredient.recipes.count +
          ::ModifierRecipe.where(ingredient_id: @ingredient.id).count +
          ::CombinationRecipeLine.where(ingredient_id: @ingredient.id).count +
          @ingredient.manufacturing_template_lines.count +
          @ingredient.output_manufacturing_templates.count
      end

      def load_suppliers_tab
        @supplier_links = @ingredient.supplier_ingredients.includes(:supplier)
      end

      def load_units_tab
        @ingredient_units = @ingredient.ingredient_units.includes(:unit_ref)
      end

      # Own field edits plus any IngredientLocation audit associated with this
      # ingredient (per-location stock changes) — one merged timeline, newest
      # first. Mixing two models means their independent `version` counters
      # aren't comparable, so this sorts by created_at instead. The id breaks
      # ties, so rows saved together never repeat or go missing between pages.
      #
      # Two views, because sales would bury the edits: "edits" (the default) and
      # "quantities". Between them they hold every row.
      def load_history_tab
        @history_view = HISTORY_VIEWS.include?(params[:view]) ? params[:view] : HISTORY_VIEWS.first
        @locations = filter_locations
        @history_users = User.where(id: @ingredient.own_and_associated_audits.reorder(nil).distinct.select(:user_id))
                             .order(:name)

        filtered = history_scope
        views = { "edits" => filtered.where("#{QUANTITY_ONLY_AUDIT_SQL} IS NOT TRUE"),
                  "quantities" => filtered.where(QUANTITY_ONLY_AUDIT_SQL) }
        @history_counts = views.transform_values(&:count)
        @pagy, @audits = pagy(:offset, views[@history_view].order(id: :desc).includes(:user, :auditable), limit: 50)
      end

      # Unknown ids are ignored rather than matching nothing.
      def history_scope
        @location_id = params[:location_id].presence.then { |id| id if @locations.any? { |loc| loc.id == id } }
        @user_id = params[:user_id].presence.then { |id| id if @history_users.any? { |user| user.id == id } }
        @start_date = filter_date(:start_date)
        @end_date = filter_date(:end_date)

        scope = @ingredient.own_and_associated_audits
        scope = scope.where(user_id: @user_id) if @user_id
        scope = scope.where(created_at: @start_date.beginning_of_day..) if @start_date
        scope = scope.where(created_at: ..@end_date.end_of_day) if @end_date
        @location_id ? scope.merge(audits_at_location(@location_id)) : scope
      end

      # Edits to the ingredient itself belong to no location. The recorded
      # location_id also finds a branch setting that has since been deleted.
      def audits_at_location(location_id)
        audits = Audited.audit_class.unscoped
        audits.where(auditable_type: "IngredientLocation",
                     auditable_id: @ingredient.ingredient_locations.where(location_id: location_id).select(:id))
              .or(audits.where(auditable_type: "StockBatch",
                               auditable_id: @ingredient.stock_batches.where(location_id: location_id).select(:id)))
              .or(audits.where(auditable_type: "IngredientLocation")
                        .where("audits.audited_changes ->> 'location_id' = ?", location_id))
      end

      def load_balance_history_chart
        @chart_days = ::Inventory::IngredientBalanceHistoryService::ALLOWED_DAYS.include?(params[:chart_days].to_i) ?
          params[:chart_days].to_i :
          ::Inventory::IngredientBalanceHistoryService::DEFAULT_DAYS
        # Blank means every location — the ingredient's own total, which is the
        # only figure that includes movements recorded without a location.
        @chart_location = @stock_locations.find { |loc| loc.id == params[:chart_location_id] }
        @balance_history = ::Inventory::IngredientBalanceHistoryService.new(
          ingredient: @ingredient,
          days: @chart_days,
          location: @chart_location
        ).call
      end

      # The product fields this user may set. A field they may not change is
      # dropped here whatever the request sent, as the form leaves it out.
      #
      # On-hand is an opening balance, typed once while adding the product. From
      # then on stock changes only through movements (Adjust stock, invoices,
      # counts), so every change leaves a record.
      def permitted_product_fields
        policy = inventory_policy
        adding = @ingredient.nil? || @ingredient.new_record?
        fields = []
        if adding ? policy.add_products? : policy.edit_products?
          fields += [:name, :code, :ingredient_category_id, :active, :shelf_life_days, :all_locations,
                     :item_type, :expense_category_id, :supply_location_id, { restricted_location_ids: [] }]
        end
        fields << :unit_id if policy.edit_units? || adding
        if policy.edit_units?
          fields += [:count_unit_id,
                     { ingredient_units_attributes: %i[id unit_id base_units_per_unit purchase_unit _destroy] }]
        end
        fields += %i[reorder_threshold max_quantity] if policy.edit_levels?
        fields << :cost_per_unit_dollars if policy.edit_costs?
        fields << :selling_price_pounds if policy.edit_prices?
        fields << :quantity_on_hand if adding
        fields
      end

      def ingredient_params
        permitted = params.require(:ingredient).permit(*permitted_product_fields)
        permitted[:restricted_location_ids] = Array(permitted[:restricted_location_ids]).reject(&:blank?) if permitted.key?(:restricted_location_ids)
        # Only touch the cost when the request actually carried the field. Coercing
        # an absent key to 0 would silently wipe a maintained cost — and that value
        # drives the valuation report, menu recipe costing, and the price stamped on
        # manually added stock batches. A field that is present but blank still
        # means zero, so clearing it in the form keeps working.
        # A locked cost (Ingredient#cost_locked?) follows the running average:
        # a typed value is dropped, whatever the form sent.
        permitted.delete(:cost_per_unit_dollars) if @ingredient&.cost_locked?
        if permitted.key?(:cost_per_unit_dollars)
          dollars = permitted.delete(:cost_per_unit_dollars)
          cents = ::Inventory::UnitCost.from_form(dollars, @ingredient&.cost_per_unit_cents)
          permitted[:cost_per_unit_cents] = cents
          # Typing a *different* cost takes the number back by hand — otherwise the
          # next sync would overwrite the edit and it would look like the save was
          # lost. Re-saving the same figure (an unrelated edit through the same
          # form) leaves a derived cost derived.
          permitted[:cost_source] = "manual" if cents != @ingredient&.cost_per_unit_cents.to_d
        end

        permitted[:shelf_life_days] = nil if permitted.key?(:shelf_life_days) && permitted[:shelf_life_days].blank?
        permitted
      end
    end
  end
end
