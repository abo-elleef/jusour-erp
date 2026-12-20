# frozen_string_literal: true

# How the Reports page is laid out: which group each report sits in, and in
# what order. Groups follow the question being asked, not the module that owns
# the page — what customers owe sits beside customer sales, what we owe
# suppliers beside purchases.
#
# Reports are named by their path helper. A new report must be added here too —
# spec/models/reports_hub_spec.rb fails if not.
#
# Each group is also who may open it: one permission per group,
# "reports:<group>" (see Permission). The navs and the report controllers ask
# here instead of naming the key themselves, so moving a report to another
# group moves who can open it.
module ReportsHub
  GROUPS = {
    daily: %i[
      admin_accounting_day_review_path
      admin_accounting_root_path
      admin_accounting_kpi_scorecard_path
    ],
    statements: %i[
      profit_loss_admin_accounting_financial_statements_path
      profit_loss_by_branch_admin_accounting_financial_statements_path
      balance_sheet_admin_accounting_financial_statements_path
      cash_flow_admin_accounting_financial_statements_path
      profit_vs_cash_admin_accounting_financial_statements_path
      trial_balance_admin_accounting_ledger_reports_path
      general_ledger_admin_accounting_ledger_reports_path
      admin_accounting_tax_reports_path
    ],
    sales: %i[
      admin_accounting_sales_reports_path
      admin_accounting_sales_performance_index_path
      admin_sales_reports_path
      admin_sales_customer_statements_path
      receivable_admin_accounting_aging_reports_path
      admin_sales_customer_insights_path
      admin_accounting_customer_insights_path
      admin_sales_lead_reports_path
      admin_accounting_delivery_area_reports_path
      admin_accounting_stage_time_reports_path
      admin_accounting_pos_discounts_path
      admin_accounting_upsell_reports_path
      admin_accounting_menu_funnels_path
    ],
    menu: %i[
      admin_accounting_food_costs_path
      admin_accounting_menu_engineering_index_path
      admin_accounting_menu_trends_path
      admin_accounting_usage_reports_path
      admin_accounting_ingredient_usage_reports_path
    ],
    inventory: %i[
      admin_inventory_reports_movements_path
      admin_inventory_reports_item_card_path
      admin_inventory_reports_valuation_path
      admin_inventory_reports_stock_levels_path
      admin_inventory_reports_turnover_path
      admin_inventory_reports_stagnant_items_path
      admin_inventory_reports_count_history_path
      admin_inventory_reports_adjustments_path
      admin_inventory_reports_variance_path
      admin_inventory_reports_transfer_trends_path
    ],
    purchases: %i[
      admin_inventory_reports_vendor_purchases_summary_path
      admin_inventory_reports_vendor_basket_path
      payable_admin_accounting_aging_reports_path
    ],
    cash: %i[
      admin_accounting_treasury_movements_path
      admin_accounting_category_analysis_index_path
      admin_accounting_budgets_path
    ],
    staff: %i[
      admin_accounting_staff_payments_reports_path
      admin_accounting_labour_cost_reports_path
      admin_accounting_staff_debts_reports_path
      admin_accounting_shortage_moves_reports_path
    ]
  }.freeze

  # Report pages that are not on the hub but belong to a group: opened from a
  # report, by controller path.
  EXTRA_PAGES = {
    "admin/accounting/order_notes" => :sales
  }.freeze

  module_function

  def permission_key(group)
    "reports:#{group}"
  end

  # The permission that opens a hub report, by its path helper name.
  def permission_for_path(path_name)
    group = GROUPS.find { |_, paths| paths.include?(path_name.to_sym) }&.first
    group && permission_key(group)
  end

  # The permission that opens a request to a report controller
  # (report_controller?). An action the hub does not list (a budget update)
  # takes its controller's group — unless the controller serves reports from
  # two groups: then only the listed actions open, and this is nil (refused).
  def permission_for(controller_path, action_name)
    return permission_key(EXTRA_PAGES[controller_path]) if EXTRA_PAGES.key?(controller_path)

    actions = route_groups[controller_path]
    return nil unless actions

    group = actions[action_name.to_s] || (actions.values.uniq.one? ? actions.values.first : nil)
    group && permission_key(group)
  end

  def report_controller?(controller_path)
    EXTRA_PAGES.key?(controller_path) || route_groups.key?(controller_path)
  end

  # controller path => { action => group }, read from the routes the path
  # helpers name.
  def route_groups
    @route_groups ||= GROUPS.each_with_object({}) do |(group, paths), map|
      paths.each do |path|
        route = Rails.application.routes.named_routes.get(path.to_s.delete_suffix("_path"))
        next unless route

        (map[route.defaults[:controller]] ||= {})[route.defaults[:action]] = group
      end
    end
  end
end
