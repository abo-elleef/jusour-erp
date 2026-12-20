# frozen_string_literal: true

module Admin
  class MenuItemsController < BaseController
    # The Sales tab shares the reports' saved date range (see SessionDateRange),
    # so moving between a report and an item keeps the same dates.
    include SessionDateRange

    # Header sort key => SQL. Name, code and category ignore case.
    SORT_COLUMNS = {
      "code" => "LOWER(menu_items.code)",
      "name" => "LOWER(menu_items.name)",
      "category" => "LOWER(categories.name)",
      "price" => "menu_items.base_price_cents",
      "tax" => "menu_items.tax_category",
      "status" => "menu_items.available"
    }.freeze
    # Status filter: active (available on the POS) is the default view.
    STATUS_FILTERS = %w[active inactive all].freeze
    DEFAULT_STATUS_FILTER = "active"

    before_action :set_menu_item, only: %i[show edit update destroy]
    before_action :set_can_edit, only: %i[show update]

    # Show page: a shell plus one Turbo frame that lazy-loads the active tab
    # from the same URL (?tab=), like the customer and supplier pages. It is
    # also where the item is edited: each tab saves its own part in place
    # (details, option groups, recipe), so there is no separate edit page.
    TAB_FRAME = "menu_item_tab"
    TABS = %w[overview options recipe sales history].freeze
    TAB_PAGE_SIZE = 25
    SALES_SORTS = {
      "date" => "orders.business_date %{dir}, orders.created_at %{dir}",
      "quantity" => "order_items.quantity %{dir}",
      # The expression, not its alias: pagy's count query keeps the ORDER BY
      # but drops the select that defines the alias.
      "amount" => "(#{::Accounting::RevenueCalculator::ORDER_ITEM_LINE_REVENUE}) %{dir}"
    }.freeze
    # Same keys when the table is grouped into one row per business day.
    SALES_DAY_SORTS = {
      "date" => "orders.business_date %{dir}",
      "quantity" => "SUM(order_items.quantity) %{dir}, orders.business_date DESC",
      "amount" => "SUM(#{::Accounting::RevenueCalculator::ORDER_ITEM_LINE_REVENUE}) %{dir}, orders.business_date DESC"
    }.freeze

    def index
      scope = policy_scope(MenuItem).includes(:category, :modifier_groups, image_attachment: :blob)
      @total_count = scope.count
      @sort = SORT_COLUMNS.key?(params[:sort].to_s) ? params[:sort].to_s : nil
      @direction = params[:dir].to_s == "desc" ? "desc" : "asc"
      @menu_items = scope.joins(:category)
      @menu_items = @menu_items.order(Arel.sql("#{SORT_COLUMNS[@sort]} #{@direction.upcase}")) if @sort
      # Unsorted (and as the tiebreak): the menu's own order, as on the POS.
      @menu_items = @menu_items.order("categories.position ASC, menu_items.position ASC, menu_items.name ASC")
      if params[:category_id].present?
        @menu_items = @menu_items.where(category_id: params[:category_id])
        @filtered_category_id = params[:category_id]
      end
      @status_filter = STATUS_FILTERS.include?(params[:status].to_s) ? params[:status].to_s : DEFAULT_STATUS_FILTER
      case @status_filter
      when "active" then @menu_items = @menu_items.where(available: true)
      when "inactive" then @menu_items = @menu_items.where(available: false)
      end
      if (@search = params[:search].to_s.strip).present?
        @menu_items = @menu_items.where("menu_items.name ILIKE :s OR menu_items.code ILIKE :s OR menu_items.description ILIKE :s", s: "%#{@search}%")
      end
      @categories = Category.active.ordered
      authorize MenuItem
    end

    def show
      authorize @menu_item
      @tabs = TABS
      @tab = TABS.include?(params[:tab]) ? params[:tab] : TABS.first
      return unless turbo_frame_request_id == TAB_FRAME

      send(:"load_#{@tab}_tab")
      # The admin layout is set explicitly and would override turbo-rails'
      # bare frame layout.
      render "tab", layout: "turbo_rails/frame"
    end

    def new
      @menu_item = MenuItem.new(available: true, tax_category: "food")
      load_modifier_groups_for_form
      @categories = Category.active.ordered
      authorize @menu_item
    end

    def create
      @menu_item = MenuItem.new(menu_item_params)
      authorize @menu_item
      if save_with_modifier_groups { @menu_item.save }
        # Straight to the new item, where its recipe is added next.
        redirect_to admin_menu_item_path(@menu_item), notice: t("flash.menu_item.created")
      else
        load_modifier_groups_for_form
        @categories = Category.active.ordered
        render :new, status: :unprocessable_entity
      end
    end

    # Editing happens on the show page's tabs; old links land there.
    def edit
      authorize @menu_item
      redirect_to admin_menu_item_path(@menu_item)
    end

    # Two forms post here. The Details tab (whole page, so the header's name
    # and badge follow) and the Options tab (inside the tab frame, so the page
    # keeps its scroll). Each comes back to its own tab.
    def update
      authorize @menu_item
      options = params[:section] == "options"
      if save_with_modifier_groups { @menu_item.update(menu_item_params) }
        if options
          redirect_to admin_menu_item_path(@menu_item, tab: "options"), notice: t("flash.menu_item.updated")
        else
          redirect_to admin_menu_item_path(@menu_item), notice: t("flash.menu_item.updated")
        end
      else
        @tabs = TABS
        @tab = options ? "options" : "overview"
        send(:"load_#{@tab}_tab")
        if options
          render "tab", layout: "turbo_rails/frame", status: :unprocessable_entity
        else
          # The whole page again, the tab drawn in place with the errors.
          @inline_tab = true
          render :show, status: :unprocessable_entity
        end
      end
    end

    def destroy
      authorize @menu_item
      if @menu_item.order_items.exists? || @menu_item.combo_items.exists?
        redirect_to admin_menu_items_path,
                    alert: t("flash.menu_item.cannot_delete_used")
        return
      end
      @menu_item.destroy
      redirect_to admin_menu_items_path, notice: t("flash.menu_item.removed")
    end

    private

    def set_menu_item
      @menu_item = MenuItem.includes(:modifier_groups).find(params[:id])
    end

    def set_can_edit
      @can_edit = policy(@menu_item).update?
    end

    # Details (a form for those who may edit) and where it sells at what price.
    def load_overview_tab
      # Every active branch (central kitchens make, they do not sell), with the
      # item's row there if it has one; no row reads as not on sale.
      rows = @menu_item.location_menu_items.index_by(&:location_id)
      @branch_rows = policy_scope(Location).active.branches.ordered.map { |location| [location, rows[location.id]] }
      @categories = Category.active.ordered if @can_edit
    end

    # The option groups the cashier picks from (ticked here for those who may edit).
    def load_options_tab
      @attachments = @menu_item.menu_item_modifier_groups.includes(modifier_group: :modifiers)
      load_modifier_groups_for_form if @can_edit
    end

    # What one of it uses: the item recipe, and per combination when the item
    # has a recipe matrix. The tab opens as a page to read (every version side
    # by side); ?edit=1 is the form behind its Edit button, and so is an opened
    # matrix row (?open=), where the row's saves come back to.
    # Lines read dearest first, within each ingredient category.
    def load_recipe_tab
      @recipe_edit = @can_edit && (params[:edit].present? || params.key?(:open))
      @recipes = @menu_item.recipes.joins(:ingredient).includes(:unit_ref, ingredient: [:unit_ref, :ingredient_category, :ingredient_units])
        .sort_by { |r| [-(r.base_quantity_used * r.ingredient.cost_per_unit_cents).round, r.ingredient.name] }
      if @recipe_edit
        @recipe_ingredients = Ingredient.active.stocked.includes(:ingredient_units, :ingredient_category)
          .where.not(id: @recipes.map(&:ingredient_id)).order(:name)
      end
      # The branches selling it, each with its own price and food cost target,
      # for the food cost line per branch above the recipe.
      @recipe_branch_rows = @menu_item.location_menu_items.available.includes(:location)
        .merge(policy_scope(Location).active.branches.ordered).joins(:location)
        .map { |lmi| [lmi.location, lmi.effective_price_cents] }
      @recipe_matrix = ::Inventory::RecipeMatrix.new(@menu_item)
      # The matrix row opened to show (and edit) its full recipe. Present but
      # empty is the row with no option chosen in any group.
      @open_key = (CombinationRecipe.key_for(params[:open].to_s.split(",")) if params.key?(:open))
      if @recipe_edit && @open_key
        @matrix_ingredients = Ingredient.active.stocked.includes(:ingredient_units, :ingredient_category).order(:name)
      end
      # Every other option group: what each option adds or removes on top of
      # the recipe above. Groups ticked as "changes the recipe" are shown by
      # the matrix instead, where those option recipes are replaced.
      @option_groups = @recipe_matrix.attachments.reject(&:recipe_matrix)
      if @recipe_edit
        # These recipes belong to the group, so a change reaches every item
        # using it: the form says how many.
        @option_group_item_counts = MenuItemModifierGroup.where(modifier_group_id: @option_groups.map(&:modifier_group_id))
          .group(:modifier_group_id).distinct.count(:menu_item_id)
        return
      end

      # Every version side by side, on top. Its groups are not add-ons too, and
      # the add-ons are costed on the standard version, a sandwich as sold.
      versions = ::Inventory::VersionComparison.new(@recipe_matrix)
      return unless versions.any?

      @versions = versions
      @option_groups -= versions.attachments
      @addon_branch_rows = @recipe_branch_rows.map { |location, price| [location, price + versions.standard.extra_cents] }
    end

    # Completed sales of the item between two business days, totals first,
    # then each line, newest first. The range is the one the reports share
    # (URL, else the saved range, else this month).
    def load_sales_tab
      parse_date_range(default_start: Date.current.beginning_of_month)
      @sales_from, @sales_to = [@start_date, @end_date].minmax

      lines = OrderItem.joins(:order)
        .where(menu_item_id: @menu_item.id, orders: { status: "completed", business_date: @sales_from..@sales_to })
      @sales_units = lines.sum(:quantity)
      @sales_revenue_cents = ::Accounting::RevenueCalculator.order_item_revenue(lines)
      @sales_cost_cents = ::Inventory::ConsumptionByCombo.new(lines).cost_cents_by_menu_item.fetch(@menu_item.id, 0)
      @sales_chart = ::Accounting::SalesChartSeries.new(lines, @sales_from, @sales_to).call
      # Sales split by the choices made on the item (e.g. single vs double),
      # each with its own cost and food cost %, as on Sales & consumption.
      choices = ::Accounting::FoodCostService.new(@sales_from, @sales_to, menu_item_id: @menu_item.id)
      @sales_choices = choices.choices(choices.call[:items]).fetch(@menu_item.id, [])

      @sales_sort = SALES_SORTS.key?(params[:sort]) ? params[:sort] : "date"
      @sales_dir = params[:dir] == "asc" ? "asc" : "desc"
      @sales_by_day = params[:group] == "day"
      if @sales_by_day
        load_sales_days(lines)
      else
        scope = lines
          .select("order_items.*", "(#{::Accounting::RevenueCalculator::ORDER_ITEM_LINE_REVENUE}) AS line_revenue_cents")
          .includes(:order, :order_item_modifiers)
          .order(Arel.sql(format(SALES_SORTS[@sales_sort], dir: @sales_dir.upcase)))
        @sales_pagy, @sales_lines = pagy(:offset, scope, limit: TAB_PAGE_SIZE)
      end
    end

    # One row per business day: how many orders had the item, units and
    # revenue. Paged like the lines; the count is the number of days.
    def load_sales_days(lines)
      scope = lines.group("orders.business_date")
        .select("orders.business_date AS business_date",
                "COUNT(DISTINCT orders.id) AS orders_count",
                "SUM(order_items.quantity) AS quantity",
                "SUM(#{::Accounting::RevenueCalculator::ORDER_ITEM_LINE_REVENUE}) AS revenue_cents")
        .reorder(Arel.sql(format(SALES_DAY_SORTS[@sales_sort], dir: @sales_dir.upcase)))
      days = lines.distinct.count("orders.business_date")
      @sales_pagy, @sales_days = pagy(:offset, scope, limit: TAB_PAGE_SIZE, count: days)
    end

    def load_history_tab
      # The item's own changes plus its recipe lines' and combination recipes'.
      @audits = @menu_item.own_and_associated_audits.includes(:user).reorder(created_at: :desc, version: :desc)
    end

    def load_modifier_groups_for_form
      @all_modifier_groups = ModifierGroup.includes(:modifiers).ordered
      @assigned_modifier_group_ids = @menu_item.modifier_group_ids
      # What was ticked wins on a re-rendered form; otherwise the saved switches.
      typed = params.dig(:menu_item, :recipe_matrix_ids)
      @matrix_group_ids = typed ? Array(typed).reject(&:blank?) : @menu_item.menu_item_modifier_groups.select(&:recipe_matrix).map(&:modifier_group_id)
      # What was typed wins on a re-rendered form; otherwise the saved counts.
      @split_counts = @menu_item.menu_item_modifier_groups.to_h { |l| [l.modifier_group_id, l.split_count] }
        .merge(params.dig(:menu_item, :split_counts)&.to_unsafe_h.to_h)
    end


    # The item and its option groups save together: a split group attached
    # without a piece count is a form error, not a half-saved item.
    def save_with_modifier_groups
      saved = false
      MenuItem.transaction do
        raise ActiveRecord::Rollback unless yield

        sync_modifier_groups!(@menu_item)
        saved = true
      end
      saved
    rescue ActiveRecord::RecordInvalid => e
      raise unless e.record.is_a?(MenuItemModifierGroup)

      @menu_item.errors.add(:base, "#{e.record.modifier_group.name}: #{e.record.errors.full_messages.to_sentence}")
      false
    end

    # Only when the form had the groups in it: the Details tab does not, and
    # must leave them as they are.
    def sync_modifier_groups!(menu_item)
      return unless params[:menu_item]&.key?(:modifier_group_ids)

      ids = Array(params.dig(:menu_item, :modifier_group_ids)).reject(&:blank?)
      menu_item.menu_item_modifier_groups.where.not(modifier_group_id: ids).destroy_all
      # "Each choice has its own recipe" (the recipe matrix), when the form
      # had the switches; the model refuses it for multi-choice and split groups.
      matrix_ids = params[:menu_item].key?(:recipe_matrix_ids) ? Array(params[:menu_item][:recipe_matrix_ids]).reject(&:blank?) : nil
      ids.each_with_index do |group_id, index|
        join = menu_item.menu_item_modifier_groups.find_or_initialize_by(modifier_group_id: group_id)
        join.position = index
        join.split_count = params.dig(:menu_item, :split_counts, group_id).presence
        join.recipe_matrix = matrix_ids.include?(group_id.to_s) unless matrix_ids.nil?
        join.save!
      end
    end

    def menu_item_params
      params.fetch(:menu_item, {}).permit(
        :category_id, :name, :code, :description, :kitchen_details, :base_price_pounds, :tax_category,
        :available, :position, :image
      )
    end
  end
end
