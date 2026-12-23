# frozen_string_literal: true

module Admin
  class ModifierGroupsController < BaseController
    # The Sales tab shares the reports' saved date range.
    include SessionDateRange

    # Show page: the header plus one Turbo frame with the tabs, so changing tab
    # or saving inside one keeps the page where it was.
    TAB_FRAME = "modifier_group_tab"
    TABS = %w[options items sales history].freeze
    HISTORY_PAGE_SIZE = 50

    SORTS = {
      "name" => ->(group) { group.name.strip.downcase },
      "type" => ->(group) { [ModifierGroup::CHOICE_TYPES.index(group.choice_type), group.name.strip.downcase] },
      "options" => ->(group) { group.modifiers.size },
      "items" => ->(group) { group.menu_item_modifier_groups.size }
    }.freeze

    before_action :set_modifier_group, only: %i[show edit update destroy]

    # Not paged: a menu has a few dozen groups, and the order they are dragged
    # into only means something on the whole list.
    def index
      authorize ModifierGroup
      @search = params[:search].to_s.strip
      @type = params[:type].presence_in(ModifierGroup::CHOICE_TYPES)
      groups = filtered_groups.includes(:modifiers, :menu_item_modifier_groups).ordered.to_a
      groups.select! { |group| group.choice_type == @type } if @type

      # Counted within the search and type, so a tab says what it will open.
      unused = groups.select { |group| group.menu_item_modifier_groups.empty? }
      @counts = { "all" => groups.size, "unused" => unused.size }
      @tab = params[:tab] == "unused" ? "unused" : "all"
      @groups = @tab == "unused" ? unused : groups

      @sort = params[:sort].presence_in(SORTS.keys)
      @direction = params[:dir] == "desc" ? "desc" : "asc"
      if @sort
        @groups = @groups.sort_by(&SORTS.fetch(@sort))
        @groups.reverse! if @direction == "desc"
      end
      @filtered = @search.present? || @type.present?
      @reorderable = !@filtered && @tab == "all" && @sort.nil? && policy(ModifierGroup).update?
      @deletable_ids = deletable_ids(@groups)
    end

    def show
      authorize @modifier_group
      load_tab(params[:tab])
      # The admin layout is set explicitly and would override turbo-rails'
      # bare frame layout.
      render "tab", layout: "turbo_rails/frame" if turbo_frame_request_id == TAB_FRAME
    end

    def new
      @modifier_group = ModifierGroup.new(required: false, multi_select: false)
      authorize @modifier_group
    end

    def create
      @modifier_group = ModifierGroup.new(modifier_group_params)
      authorize @modifier_group
      if @modifier_group.save
        redirect_to admin_modifier_group_path(@modifier_group), notice: t("flash.modifier_group.created")
      else
        render :new, status: :unprocessable_entity
      end
    end

    def edit
      authorize @modifier_group
    end

    # Two forms post here: the group's settings (its own page) and the Options
    # tab's table, inside the tab frame.
    def update
      authorize @modifier_group
      options = params[:section] == "options"
      if @modifier_group.update(options ? options_params : modifier_group_params)
        redirect_to admin_modifier_group_path(@modifier_group),
                    notice: t(options ? "flash.modifier_group.options_saved" : "flash.modifier_group.updated")
      elsif options
        load_tab("options")
        render "tab", layout: "turbo_rails/frame", status: :unprocessable_entity
      else
        render :edit, status: :unprocessable_entity
      end
    end

    def destroy
      authorize @modifier_group
      if @modifier_group.menu_items.exists?
        redirect_to admin_modifier_groups_path,
                    alert: t("flash.modifier_group.cannot_delete_assigned")
        return
      end
      if @modifier_group.ordered?
        redirect_to admin_modifier_groups_path,
                    alert: t("flash.modifier_group.cannot_delete_used")
        return
      end
      @modifier_group.destroy!
      redirect_to admin_modifier_groups_path, notice: t("flash.modifier_group.removed")
    end

    # The dragged order, also given to every item (see ModifierGroup.reorder!).
    def reorder
      authorize ModifierGroup, :update?
      ModifierGroup.reorder!(dragged_ids)
      head :ok
    end

    private

    def set_modifier_group
      @modifier_group = ModifierGroup.find(params[:id])
    end

    # By the group's own names or by one of its options.
    def filtered_groups
      groups = policy_scope(ModifierGroup)
      return groups if @search.blank?

      term = "%#{ModifierGroup.sanitize_sql_like(@search)}%"
      groups.where("modifier_groups.name ILIKE :term OR modifier_groups.public_name ILIKE :term", term: term)
            .or(groups.where(id: Modifier.where("modifiers.name ILIKE ?", term).select(:modifier_group_id)))
    end

    # Unused groups whose options were never ordered, in one query.
    def deletable_ids(groups)
      unused = groups.select { |group| group.menu_item_modifier_groups.empty? && policy(group).destroy? }.map(&:id)
      return [] if unused.empty?

      unused - Modifier.where(modifier_group_id: unused).joins(:order_item_modifiers).distinct.pluck(:modifier_group_id)
    end

    def dragged_ids
      positions = params.require(:positions).permit!.to_h
      positions.sort_by { |_, position| position.to_i }.map(&:first)
    end

    def load_tab(tab)
      @tab = tab.presence_in(TABS) || TABS.first
      send(:"load_#{@tab}_tab")
    end

    # The rows come from the group's own loaded list, so a save that failed
    # shows what was typed.
    def load_options_tab
      @options = @modifier_group.modifiers.load.target
      saved = @options.select(&:persisted?)
      ActiveRecord::Associations::Preloader.new(
        records: saved, associations: { modifier_recipes: [:unit_ref, { ingredient: %i[unit_ref ingredient_units] }] }
      ).call
      @ordered_ids = OrderItemModifier.where(modifier_id: saved.map(&:id)).distinct.pluck(:modifier_id)
    end

    def load_items_tab
      @links = @modifier_group.menu_item_modifier_groups.includes(menu_item: :category)
        .sort_by { |link| [link.menu_item.category.position || 0, link.menu_item.category.name, link.menu_item.name] }
      @choice_recipe_item_ids = CombinationRecipe.where(menu_item_id: @links.map(&:menu_item_id)).distinct.pluck(:menu_item_id)
      @other_items = MenuItem.where.not(id: @links.map(&:menu_item_id)).includes(:category)
        .sort_by { |item| [item.category.position || 0, item.category.name, item.name] }
    end

    def load_sales_tab
      parse_date_range(default_start: Date.current.beginning_of_month)
      @start_date, @end_date = [@start_date, @end_date].minmax
      @branches = policy_scope(Location).active.branches.ordered
      @location_id = params[:location_id].presence_in(@branches.map(&:id))
      @compare = ::Accounting::ComparePeriod.new(
        start_date: @start_date, end_date: @end_date, mode: params[:compare],
        custom_start: safe_date_param(:compare_start), custom_end: safe_date_param(:compare_end)
      )
      @sales = ::Accounting::ModifierGroupSales.new(
        group: @modifier_group, range: @start_date..@end_date, compare_range: @compare.range, location_id: @location_id
      )
    end

    def load_history_tab
      @pagy, @audits = pagy(:offset, @modifier_group.full_history, limit: HISTORY_PAGE_SIZE)
    end

    def modifier_group_params
      params.require(:modifier_group).permit(:name, :public_name, :required, :choice_type, :multi_select,
                                             :max_selections, :position, :split, split_counts: {})
    end

    def options_params
      params.require(:modifier_group).permit(modifiers_attributes: %i[id name price_adjustment_pounds])
    end
  end
end
