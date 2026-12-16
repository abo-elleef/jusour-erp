# frozen_string_literal: true

# The catalog of tab/section-level capabilities the app checks. This is the
# SOURCE OF TRUTH for *what permissions exist* — code must know which keys it
# checks. *Which role has which permission* lives in the DB (roles.permissions),
# so owners can customise per company.
#
# Checks are always `current_user.can?("accounting:ledgers")` — never role names.
module Permission
  # key   — the capability string checked in code
  # group — for grouping in the (future) role-editor UI
  CATALOG = [
    { key: "dashboard:view",          group: "operations" },
    { key: "orders:view",             group: "operations" },
    { key: "orders:refund",           group: "operations" },
    # Complete an order that still owes money (hand it over now, collect later).
    # Without it a POS user completes only fully paid orders — see OrderPolicy#complete?.
    { key: "orders:complete_unpaid",  group: "operations" },
    # Call center: send phone / WhatsApp orders to a branch as requests a cashier
    # there accepts (CallCenter::OrdersController). No drawer, no register.
    { key: "orders:take_remote",      group: "operations" },
    { key: "menu:manage",             group: "operations" },
    { key: "customers:manage",        group: "operations" },
    # delete = out of the lists, restorable; destroy = gone for good. See CustomerPolicy.
    { key: "customers:delete",        group: "operations" },
    { key: "customers:destroy",       group: "operations" },

    # Products, quantities and stock levels, with no money: costs and selling
    # prices have their own keys below. See InventoryPolicy.
    { key: "inventory:view",          group: "inventory" },
    { key: "inventory:add_products",  group: "inventory" },
    { key: "inventory:edit_products", group: "inventory" },
    { key: "inventory:delete_products", group: "inventory" },
    { key: "inventory:edit_units",    group: "inventory" },
    { key: "inventory:edit_levels",   group: "inventory" },
    # Cost, average cost, stock value, margin, supplier prices and the pages
    # that are all about them (supplier invoices, valuation…).
    { key: "inventory:view_costs",    group: "inventory" },
    { key: "inventory:edit_costs",    group: "inventory" },
    { key: "inventory:view_prices",   group: "inventory" },
    { key: "inventory:edit_prices",   group: "inventory" },
    { key: "inventory:adjust_stock",  group: "inventory" },
    { key: "inventory:transfer_stock", group: "inventory" },
    # Stock takes, supplier invoices and credit notes, manufacturing templates.
    { key: "inventory:manage",        group: "inventory" },
    # Suppliers, categories and the units list.
    { key: "inventory:settings",      group: "inventory" },
    { key: "inventory:finance",       group: "inventory" },
    { key: "inventory:manufacturing", group: "inventory" },

    { key: "accounting:ledgers",      group: "accounting" },
    { key: "accounting:transactions", group: "accounting" },
    { key: "accounting:day_close",    group: "accounting" },
    # Move a drawer shortage (the voucher charging it) from one staff member to
    # another, with a reason. See Accounting::ReassignDrawerShortage.
    { key: "accounting:reassign_shortage", group: "accounting" },
    # Void a voucher, delete an expense or an income (takes the money back).
    # See VoucherPolicy, ExpensePolicy and IncomePolicy #destroy?.
    { key: "accounting:void_documents", group: "accounting" },
    { key: "accounting:setup",        group: "accounting" },
    { key: "accounting:audit",        group: "accounting" },

    # One per section of the Reports page (ReportsHub::GROUPS): the tick alone
    # opens that section's reports. Money inside them still follows its own
    # keys (inventory:view_costs), and sales reps limited to their own clients
    # still reach no sales report (SalesReportsAccess).
    { key: "reports:daily",           group: "reports" },
    { key: "reports:statements",      group: "reports" },
    { key: "reports:sales",           group: "reports" },
    { key: "reports:menu",            group: "reports" },
    { key: "reports:inventory",       group: "reports" },
    { key: "reports:purchases",       group: "reports" },
    { key: "reports:cash",            group: "reports" },
    { key: "reports:staff",           group: "reports" },

    { key: "attendance:log",          group: "staff" },
    { key: "attendance:view",         group: "staff" },
    { key: "attendance:penalties",     group: "staff" },
    { key: "attendance:waive_penalties", group: "staff" },
    { key: "attendance:audit",        group: "staff" },
    { key: "staff:view",              group: "staff" },
    { key: "staff:manage",            group: "staff" },
    { key: "payroll:view",            group: "staff" },
    { key: "payroll:manage",          group: "staff" },

    { key: "settings:general",        group: "settings" },
    { key: "locations:manage",        group: "settings" },
    { key: "printers:manage",         group: "settings" },
    { key: "integrations:manage",     group: "settings" },
    { key: "payments:manage",         group: "settings" },

    { key: "pos:access",              group: "apps" },
    { key: "kitchen:access",          group: "apps" },
    { key: "production:access",       group: "apps" },

    { key: "leads:view",              group: "sales" },
    { key: "leads:manage",            group: "sales" },
    { key: "sales:confirm_payments",  group: "sales" },
    { key: "sales:dispatch",          group: "sales" },
    { key: "sales:complete_shipping", group: "sales" },
    # Without it, the sales/leads area shows only your own leads, customers and
    # invoices (Sales::OwnershipScope). Distribution companies only.
    { key: "sales:see_all",           group: "sales" },
    # Start a comment thread (feedback) on any lead or customer activity you
    # can see. Reps reply on their own without it. See ActivityComments::Policy.
    { key: "sales:coach",             group: "sales" },
    # Set up bundles (fixed-price product sets) — it sets a selling price.
    { key: "sales:manage_bundles",    group: "sales" },
    { key: "storefront:manage",       group: "sales" },

    # Customer tickets (complaints). manage = open, comment, move up to
    # resolved on tickets you can see; assign = reassign, close, reopen and
    # see every ticket. See Ticket.
    { key: "tickets:manage",          group: "tickets" },
    { key: "tickets:assign",          group: "tickets" }
  ].freeze

  KEYS = CATALOG.map { |p| p[:key] }.freeze
  GROUPS = CATALOG.map { |p| p[:group] }.uniq.freeze

  # Seeded defaults for the built-in roles. Owners can edit these per company
  # afterwards (that's the whole point of DB-backed roles) — these are just the
  # starting point. `key` marks them as system roles.
  BUILTIN_ROLES = {
    "owner" => {
      name: "Owner",
      permissions: KEYS # full access
    },
    "super_manager" => {
      name: "Super manager",
      # broad, minus owner-only fiscal config and customer deletion
      permissions: KEYS - %w[integrations:manage payments:manage accounting:audit customers:delete customers:destroy]
    },
    "manager" => {
      name: "Manager",
      permissions: %w[
        dashboard:view orders:view orders:refund orders:complete_unpaid menu:manage customers:manage
        inventory:view inventory:add_products inventory:edit_products inventory:delete_products inventory:edit_units inventory:edit_levels
        inventory:view_costs inventory:edit_costs inventory:view_prices inventory:edit_prices
        inventory:adjust_stock inventory:transfer_stock
        inventory:manage inventory:settings inventory:manufacturing
        accounting:transactions accounting:day_close
        reports:daily reports:statements reports:sales reports:menu reports:inventory reports:purchases reports:cash
        attendance:log attendance:view attendance:penalties attendance:waive_penalties attendance:audit staff:view locations:manage printers:manage
        pos:access kitchen:access production:access
        leads:view leads:manage sales:confirm_payments
        sales:dispatch sales:complete_shipping sales:see_all sales:coach sales:manage_bundles storefront:manage
        tickets:manage tickets:assign
      ]
    },
    "sub_manager" => {
      name: "Sub-manager",
      # Runs the floor, logs attendance, and closes out the day's drawers — but no
      # other accounting: recording spend stays with the roles above.
      permissions: %w[
        dashboard:view orders:view orders:complete_unpaid menu:manage customers:manage
        inventory:view inventory:view_costs inventory:view_prices
        accounting:day_close
        reports:inventory reports:purchases
        attendance:log attendance:view pos:access kitchen:access
        leads:view leads:manage sales:confirm_payments sales:dispatch sales:see_all sales:coach
        tickets:manage tickets:assign
      ]
    },
    "accountant" => {
      name: "Accountant",
      permissions: %w[
        dashboard:view orders:view inventory:view inventory:view_costs inventory:view_prices inventory:finance inventory:manufacturing
        accounting:ledgers accounting:transactions accounting:day_close accounting:reassign_shortage accounting:void_documents
        accounting:setup
        reports:daily reports:statements reports:sales reports:menu reports:inventory reports:purchases reports:cash reports:staff
        attendance:view attendance:penalties attendance:waive_penalties staff:view staff:manage payroll:view payroll:manage
        settings:general locations:manage printers:manage pos:access sales:confirm_payments
        sales:see_all
      ]
    },
    "cashier" => {
      name: "Cashier",
      permissions: %w[pos:access]
    },
    "kitchen" => {
      name: "Kitchen",
      permissions: %w[kitchen:access production:access]
    }
  }.freeze

  def self.valid?(key)
    KEYS.include?(key.to_s)
  end
end
