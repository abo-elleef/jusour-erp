# frozen_string_literal: true

module Admin
  # Menu > Upsell: the suggestions the POS offers when the cashier places or
  # charges an order. One rule is one suggestion; the list order is the order the
  # popup shows them in.
  class UpsellRulesController < BaseController
    before_action :set_upsell_rule, only: %i[edit update destroy]

    def index
      authorize UpsellRule
      @upsell_rules = policy_scope(UpsellRule).includes(:modifier, menu_item: :category).ordered
      @categories_by_id = Category.all.index_by(&:id)
      @menu_items_by_id = MenuItem.where(id: @upsell_rules.flat_map(&:trigger_menu_item_ids)).index_by(&:id)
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

    def load_form_data
      @menu_items = MenuItem.ordered.includes(:category, modifier_groups: :modifiers)
      @categories = Category.ordered
    end

    def upsell_rule_params
      params.require(:upsell_rule).permit(
        :menu_item_id, :modifier_id, :position, :active,
        trigger_category_ids: [], trigger_menu_item_ids: [], skip_category_ids: []
      )
    end
  end
end
