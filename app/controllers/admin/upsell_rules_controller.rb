# frozen_string_literal: true

module Admin
  # Menu > Upsell: the suggestions the POS offers when the cashier places or
  # charges an order. One rule is one suggestion; the list order is the order the
  # popup shows them in.
  class UpsellRulesController < BaseController
    before_action :set_upsell_rule, only: %i[edit update destroy]

    STATUS_FILTERS = %w[all active off].freeze
    STATS_DAYS = 30

    def index
      authorize UpsellRule
      scope = policy_scope(UpsellRule)
      @status = STATUS_FILTERS.include?(params[:status]) ? params[:status] : "all"
      @counts = { "all" => scope.count, "active" => scope.where(active: true).count }
      @counts["off"] = @counts["all"] - @counts["active"]
      @upsell_rules = scope.includes(:modifier, menu_item: :category).ordered
      @upsell_rules = @upsell_rules.where(active: @status == "active") unless @status == "all"
      load_card_data(@upsell_rules)
      @upsell_settings = UpsellSettings.current
    end

    def new
      @upsell_rule = UpsellRule.new(active: true, position: (UpsellRule.maximum(:position) || 0) + 1)
      authorize @upsell_rule
      load_form_data
    end

    def create
      @upsell_rule = UpsellRule.new(upsell_rule_params)
      authorize @upsell_rule
      if @upsell_rule.save
        redirect_to admin_upsell_rules_path, notice: t("flash.upsell_rule.created")
      else
        load_form_data
        render :new, status: :unprocessable_entity
      end
    end

    def edit
      authorize @upsell_rule
      load_form_data
    end

    def update
      authorize @upsell_rule
      if @upsell_rule.update(upsell_rule_params)
        # The on/off switch on a card: swap just that card, so the page keeps its place.
        if turbo_frame_request_id == helpers.dom_id(@upsell_rule)
          load_card_data([@upsell_rule])
          return render partial: "rule", locals: { rule: @upsell_rule }
        end
        redirect_to admin_upsell_rules_path, notice: t("flash.upsell_rule.updated")
      else
        load_form_data
        render :edit, status: :unprocessable_entity
      end
    end

    def destroy
      authorize @upsell_rule
      @upsell_rule.destroy
      redirect_to admin_upsell_rules_path, notice: t("flash.upsell_rule.removed"), status: :see_other
    end

    private

    def set_upsell_rule
      @upsell_rule = UpsellRule.find(params[:id])
    end

    # Lookups for the rule cards: the menu (to show a fully picked category as one
    # chip), and how often each rule was shown and taken in the last STATS_DAYS
    # days (cancelled orders left out).
    def load_card_data(rules)
      @card_categories = Category.ordered.to_a
      @card_items_by_category = MenuItem.ordered.select(:id, :name, :category_id).group_by(&:category_id)
      @stats = UpsellEvent.joins(:order)
                          .where(upsell_rule_id: rules.map(&:id), created_at: STATS_DAYS.days.ago..)
                          .where.not(orders: { status: "cancelled" })
                          .group(:upsell_rule_id)
                          .pluck(:upsell_rule_id, Arel.sql("COUNT(*)"), Arel.sql("COUNT(upsell_events.accepted_at)"))
                          .to_h { |id, shown, added| [id, { shown: shown, added: added }] }
    end

    def load_form_data
      @menu_items = MenuItem.ordered.includes(:category, modifier_groups: :modifiers)
      @categories = Category.ordered
    end

    def upsell_rule_params
      params.require(:upsell_rule).permit(
        :menu_item_id, :modifier_id, :position, :active,
        trigger_menu_item_ids: [], skip_menu_item_ids: []
      )
    end
  end
end
