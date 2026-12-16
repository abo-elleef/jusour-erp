# frozen_string_literal: true

# Single source of truth for the Inventory section's sidebar + tools nav.
# Most tabs share inventory:view (section gate); the manufacturing tab carries
# its own key, and tabs that are all about money also need inventory:view_costs.
# A tab with several permissions needs every one of them.
module InventoryNav
  GROUPS = [
    {
      key: :operations, icon: :operations, label: "inventory.tools.groups.operations",
      tabs: [
        { controller: "vendor_invoices", label: "inventory.tools.vendor_invoices",
          path: :admin_inventory_vendor_invoices_path, permission: %w[inventory:view inventory:view_costs] },
        { controller: "vendor_credit_notes", label: "inventory.tools.vendor_credit_notes",
          path: :admin_inventory_vendor_credit_notes_path, permission: %w[inventory:view inventory:view_costs] },
        { controller: "stock_transfers",
          controllers: %w[stock_transfers stock_transfer_templates],
          label: "inventory.tools.stock_transfers",
          path: :admin_inventory_stock_transfers_path, permission: "inventory:view" },
        { controller: "suppliers", label: "inventory.tools.suppliers",
          path: :admin_inventory_suppliers_path, permission: "inventory:view" },
        { controller: "ingredients", label: "inventory.tools.ingredients",
          path: :admin_inventory_ingredients_path, permission: "inventory:view" },
        { controller: "product_families",
          controllers: %w[product_families product_family_options product_family_variants option_presets variant_grouping],
          label: "inventory.tools.product_families",
          path: :admin_inventory_product_families_path, permission: "inventory:view",
          feature: :variants },
        { controller: "ingredient_availabilities", label: "inventory.tools.ingredient_availabilities",
          path: :admin_inventory_ingredient_availabilities_path, permission: "inventory:view" },
        { controller: "import_shipments", label: "inventory.tools.import_shipments",
          path: :admin_inventory_import_shipments_path, permission: %w[inventory:view inventory:view_costs],
          feature: :landed_cost },
        { controller: "manufacturing_templates",
          controllers: %w[manufacturing_templates manufacturing_runs manufacturing_template_lines],
          label: "inventory.tools.manufacturing",
          path: :admin_inventory_manufacturing_templates_path, permission: "inventory:manufacturing",
          feature: :manufacturing },
        { controller: "stock_takes", label: "inventory.tools.stock_takes",
          path: :admin_inventory_stock_takes_path, permission: "inventory:view" },
        { controller: "ingredient_categories", label: "inventory.tools.ingredient_categories",
          path: :admin_inventory_ingredient_categories_path, permission: "inventory:view" },
        { controller: "units", label: "inventory.tools.units",
          path: :admin_inventory_units_path, permission: "inventory:view" },
        { controller: "unit_conversions", label: "inventory.tools.unit_conversions",
          path: :admin_inventory_unit_conversions_path, permission: "inventory:view" },
        { controller: "batch_price_checks", label: "inventory.tools.batch_price_checks",
          path: :admin_inventory_batch_price_checks_path, permission: %w[inventory:view inventory:view_costs] },
        { controller: "running_average_switches", label: "inventory.tools.running_average_switch",
          path: :admin_inventory_running_average_switch_path, permission: %w[inventory:view inventory:view_costs] },
        { controller: "units_setup", label: "inventory.tools.units_setup",
          path: :admin_inventory_units_setup_index_path, permission: "inventory:view" }
      ]
    },
    {
      key: :reports, icon: :reports, label: "inventory.tools.groups.reports",
      tabs: [
        { controller: "reports", action: "movements", label: "inventory.tools.movements",
          path: :admin_inventory_reports_movements_path, permission: "inventory:view",
          description: "inventory.reports.movements.description" },
        { controller: "reports", action: "valuation", label: "inventory.tools.valuation",
          path: :admin_inventory_reports_valuation_path, permission: %w[inventory:view inventory:view_costs],
          description: "inventory.reports.valuation.description" },
        { controller: "reports", action: "variance", label: "inventory.tools.variance",
          path: :admin_inventory_reports_variance_path, permission: "inventory:view",
          description: "inventory.reports.variance.description" },
        { controller: "reports", action: "transfer_trends", label: "inventory.tools.transfer_trends",
          path: :admin_inventory_reports_transfer_trends_path, permission: "inventory:view",
          description: "inventory.reports.transfer_trends.description" },
        { controller: "reports", action: "vendor_basket", label: "inventory.tools.vendor_basket",
          path: :admin_inventory_reports_vendor_basket_path, permission: %w[inventory:view inventory:view_costs],
          description: "inventory.reports.vendor_basket.description" },
        { controller: "reports", action: "vendor_purchases_summary", label: "inventory.tools.vendor_purchases_summary",
          path: :admin_inventory_reports_vendor_purchases_summary_path, permission: %w[inventory:view inventory:view_costs],
          description: "inventory.reports.vendor_purchases_summary.description" },
        { controller: "reports", action: "item_card", label: "inventory.tools.item_card",
          path: :admin_inventory_reports_item_card_path, permission: "inventory:view",
          description: "inventory.reports.item_card.description" },
        { controller: "reports", action: "count_history", label: "inventory.tools.count_history",
          path: :admin_inventory_reports_count_history_path, permission: "inventory:view",
          description: "inventory.reports.count_history.description" },
        { controller: "reports", action: "adjustments", label: "inventory.tools.adjustments",
          path: :admin_inventory_reports_adjustments_path, permission: %w[inventory:view inventory:view_costs],
          description: "inventory.reports.adjustments.description" },
        { controller: "reports", action: "stock_levels", label: "inventory.tools.stock_levels",
          path: :admin_inventory_reports_stock_levels_path, permission: "inventory:view",
          description: "inventory.reports.stock_levels.description" },
        { controller: "reports", action: "stagnant_items", label: "inventory.tools.stagnant_items",
          path: :admin_inventory_reports_stagnant_items_path, permission: "inventory:view",
          description: "inventory.reports.stagnant_items.description" },
        { controller: "reports", action: "turnover", label: "inventory.tools.turnover",
          path: :admin_inventory_reports_turnover_path, permission: %w[inventory:view inventory:view_costs],
          description: "inventory.reports.turnover.description" }
      ]
    }
  ].freeze
end
