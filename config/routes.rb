# frozen_string_literal: true

Rails.application.routes.draw do
  # Paymob's signed transaction callback for one company's card orders. Before
  # the storefront-host block, so it answers on whichever host Paymob was given.
  post "webhooks/paymob/:company_slug", to: "public/paymob_webhooks#create", as: :paymob_webhook

  # Before the client hosts below, so every host answers it.
  get "robots.txt", to: "public/robots#show", as: :robots, defaults: { format: :text }

  # Storefronts on their own subdomain (acme.<storefront_domain>). Must come
  # first: on a storefront host nothing else of the app may match, sign-in included.
  constraints(->(request) { Storefront.host_match?(request) }) do
    scope module: :public, as: :storefront_host do
      get "/", to: "storefronts#show", as: :home
      get "p/:listing_slug", to: "storefront_products#show", as: :product
      get "bundles/:bundle_slug", to: "storefront_bundles#show", as: :bundle
      get "pages/:page_slot", to: "storefront_pages#show", as: :page
      get "sitemap.xml", to: "storefronts#sitemap", as: :sitemap, defaults: { format: :xml }
      get "basket", to: "storefront_orders#new", as: :basket
      post "basket/quote", to: "storefront_orders#quote", as: :basket_quote
      post "orders", to: "storefront_orders#create", as: :orders
      get "orders/:token", to: "storefront_orders#show", as: :order
      post "orders/:token/pay", to: "storefront_orders#pay", as: :order_pay
    end
    # Nothing else of the app answers on a storefront host — no sign-in page or
    # admin under a client's brand. Active Storage stays reachable for photos.
    match "*path", to: "public/storefronts#not_found", via: :all, format: false,
      # Restates the host check: a route-level constraint replaces the block's.
      constraints: ->(request) { Storefront.host_match?(request) && !request.path.start_with?("/rails/") }
  end

  # A restaurant's own domain, opening its public menu (see MenuDomain).
  constraints(->(request) { MenuDomain.match?(request) }) do
    get "/", to: "public/menus#index", as: :menu_domain_home
    get "sitemap.xml", to: "public/menus#sitemap", as: :menu_domain_sitemap, defaults: { format: :xml }
    get ":location_slug", to: "public/menus#show", as: :menu_domain_branch, format: false,
      constraints: ->(request) { MenuDomain.match?(request) && request.path.match?(%r{\A/[a-z0-9-]+/?\z}) }
    # No staff sign-in, admin or other company's menu under a restaurant's brand.
    match "*path", to: "public/storefronts#not_found", via: :all, format: false,
      constraints: ->(request) { MenuDomain.blocked?(request) }
  end

  devise_for :users, controllers: {
    sessions: "users/sessions",
    passwords: "users/passwords"
  }

  devise_for :super_admin_users, path: "super_admin/auth", controllers: {
    sessions: "super_admin/sessions"
  }, skip: %i[registrations passwords confirmations unlocks]

  namespace :super_admin do
    root to: "dashboard#index"
    resources :landing_counts, path: "landing-pages", only: %i[index]
    resources :companies do
      member do
        get :impersonate
        post :extend_subscription
      end
      resources :locations, only: %i[new create edit update]
      resources :users, only: %i[new create]
      resource :storefront_domain, only: %i[edit update]
      resource :menu_domain, only: %i[edit update]
      resource :google_verification, only: %i[edit update]
    end
  end

  root "home#index"
  # The landing page itself, for any visitor and any device (see HomeController).
  get "welcome", to: "home#welcome", as: :welcome
  # Landing pages for ads, one per business type, and their counted WhatsApp link.
  get "distribution", to: "home#distribution", as: :distribution
  get "restaurants", to: "home#restaurants", as: :restaurants
  # Prices: one page per business type, and one that asks which it is.
  get "pricing", to: "home#pricing", as: :pricing
  get "distribution/pricing", to: "home#distribution_pricing", as: :distribution_pricing
  get "restaurants/pricing", to: "home#restaurants_pricing", as: :restaurants_pricing
  get "ask/:page", to: "home#whatsapp", as: :landing_whatsapp, constraints: { page: Regexp.union(LandingCount::PAGES) }

  patch "locale", to: "locales#update", as: :locale

  # The app a company's staff install on their phones (InstalledApp): its
  # manifest and icon, fetched by the phone signed out.
  get "app-manifest/:company_id", to: "public/installed_apps#manifest", as: :installed_app_manifest, format: false
  get "app-icons/:company_id/:size.png", to: "public/installed_apps#icon", as: :installed_app_icon,
      constraints: { size: /192|512/ }, format: false

  # A branch's public menu saved to a customer's phone (MenuApp). By id, so the
  # address survives an edited branch link.
  get "menu-app-manifest/:location_id", to: "public/installed_apps#menu_manifest", as: :menu_app_manifest, format: false

  # Public terms of service (reachable signed out, e.g. from the sign-in page).
  get "terms", to: "legal#terms", as: :terms

  # The opt-out link in every scheduled email (works signed out).
  constraints(kind: /menu-trends|day-summary/) do # EmailSubscriptionsController::KINDS
    get "emails/:kind/:token", to: "email_subscriptions#show", as: :email_subscription
    patch "emails/:kind/:token", to: "email_subscriptions#update"
  end

  # Where signed-in users of a suspended / expired company land.
  get "subscription/locked", to: "subscriptions#locked", as: :subscription_locked

  # Self-service password change — every signed-in role reaches this, not just
  # the owners/accountants who can open /admin/users.
  namespace :account do
    resource :password, only: %i[edit update]
  end

  get "up" => "rails/health#show", as: :rails_health_check

  get "pos", to: "pos#index"
  post "pos/new_order", to: "pos#new_order", as: :pos_new_order
  patch "pos/apply_coupon", to: "pos#apply_coupon"
  patch "pos/redeem_points", to: "pos#redeem_points"
  patch "pos/location", to: "pos#set_location", as: :pos_set_location
  patch "pos/workstation", to: "pos#set_workstation", as: :pos_set_workstation
  patch "pos/submit", to: "pos#submit"
  patch "pos/attach_customer", to: "pos#attach_customer"
  patch "pos/customer_phone", to: "pos#customer_phone"
  post "pos/upsell", to: "pos/upsells#create", as: :pos_upsell
  patch "pos/fulfillment", to: "pos#update_fulfillment", as: :pos_update_fulfillment
  patch "pos/notes", to: "pos#update_notes", as: :pos_update_notes
  post "pos/split", to: "pos#split"
  post "pos/merge", to: "pos#merge"

  patch "pos/customer/:id", to: "pos/customers#update", as: :pos_customer

  namespace :pos do
    resource :shift, only: [:show] do
      post :open_drawer
      post :print_closing_slip
      post :clock_in
      get :count
      patch :reconcile
      patch :clock_out
      # The cashier's paid-outs on their own open drawer. Changing one = remove and add again.
      resources :paid_outs, only: %i[create destroy]
    end

    get "tables", to: "tables#index", as: :tables
    post "tables/:number/open", to: "tables#open", as: :open_table

    # Offline mode: a cached register that keeps taking cash orders and printing
    # over the LAN while the internet is down, then pushes them here afterwards.
    get "offline", to: "offline#show", as: :offline
    get "offline/snapshot", to: "offline#snapshot", as: :offline_snapshot
    post "offline/orders", to: "offline#create_order", as: :offline_orders
    get "modifier_form", to: "order_items#modifier_form", as: :modifier_form
    resources :orders, only: %i[index show destroy] do
      collection do
        post :sync_offline
        post :complete_paid
        post :collect_all_cash
      end
      member do
        post :print_receipt
        post :resume
        post :unlock_edit
        post :void
        post :complete
        post :mark_delivery
        patch :link_customer
        patch :update_fulfillment
        patch :change_payment_method
        patch :delivery_fee
        patch :discount, action: :apply_discount
        delete :discount, action: :remove_discount
      end
    end
    resources :order_items, only: %i[create update destroy]
    resources :online_order_requests, path: "online", only: %i[index show] do
      member do
        patch :accept
        patch :reject
      end
      collection do
        patch :toggle
        get :live_alert
      end
    end
    resources :print_logs, only: [] do
      collection do
        get :pending
        get :failed
      end
      member do
        get :payload
        patch :confirm
        post :retry
        post :handle
      end
    end
    resources :payments, only: [:create] do
      collection do
        post :stripe_intent
        post :capture_stripe
      end
    end
  end

  # Call center: staff away from the branches send phone / WhatsApp orders to a
  # branch as requests (CallCenter::OrdersController).
  get "call-center", to: "call_center/orders#index", as: :call_center
  get "call-center/:location_id/new", to: "call_center/orders#new", as: :new_call_center_order
  post "call-center/:location_id/quote", to: "call_center/orders#quote", as: :call_center_order_quote
  post "call-center/:location_id/orders", to: "call_center/orders#create", as: :call_center_orders
  patch "call-center/requests/:token/cancel", to: "call_center/orders#cancel", as: :cancel_call_center_order

  get "kitchen", to: "kitchen#index"
  patch "kitchen/:id/start", to: "kitchen#start", as: :kitchen_start
  patch "kitchen/:id/ready", to: "kitchen#ready", as: :kitchen_ready

  get "production", to: "production#index"
  post "production/bulk", to: "production#bulk_create", as: :production_bulk
  # Must come before the :manufacturing_template_id catch-all below, or a POST
  # here would be routed as create with "transfer_batch" as the template id.
  post "production/transfer_batch", to: "production#transfer_batch", as: :production_transfer_batch
  post "production/:manufacturing_template_id", to: "production#create", as: :production_run

  namespace :customers do
    get "search", to: "search#index"
  end

  get "receipts/:token", to: "receipts#show", as: :receipt
  post "receipts/:token/claim", to: "receipts#claim", as: :receipt_claim

  scope module: :public, path: "m" do
    get ":company_slug", to: "menus#index", as: :public_menus
    # Customer sign-in by WhatsApp code (CustomerSignIn). Above the branch menu,
    # or "sign-in" would be read as a branch slug.
    get ":company_slug/sign-in", to: "customer_sign_ins#new", as: :public_customer_sign_in
    post ":company_slug/sign-in/code", to: "customer_sign_ins#send_code", as: :public_customer_sign_in_code
    get ":company_slug/sign-in/code", to: "customer_sign_ins#code", as: :public_customer_sign_in_code_form
    post ":company_slug/sign-in/verify", to: "customer_sign_ins#verify", as: :public_customer_sign_in_verify
    delete ":company_slug/sign-in", to: "customer_sign_ins#destroy"
    get ":company_slug/:location_slug", to: "menus#show", as: :public_menu
    # Customer self-ordering (see Public::OnlineOrdersController).
    # Visit counting. Not named after visits or tracking: ad blockers drop those.
    post ":company_slug/:location_slug/seen", to: "menu_visits#create", as: :public_menu_seen
    post ":company_slug/:location_slug/seen/checkout", to: "menu_visits#checkout", as: :public_menu_checkout_seen
    post ":company_slug/:location_slug/quote", to: "online_orders#quote", as: :public_online_order_quote
    post ":company_slug/:location_slug/orders", to: "online_orders#create", as: :public_online_orders
    get ":company_slug/order/:token", to: "online_orders#show", as: :public_online_order
  end

  # Storefront by path — always works, before (or without) a subdomain.
  scope module: :public, path: "s/:company_slug", as: :public_storefront do
    get "/", to: "storefronts#show", as: :home
    get "p/:listing_slug", to: "storefront_products#show", as: :product
    get "bundles/:bundle_slug", to: "storefront_bundles#show", as: :bundle
    get "pages/:page_slot", to: "storefront_pages#show", as: :page
    get "sitemap.xml", to: "storefronts#sitemap", as: :sitemap, defaults: { format: :xml }
    get "basket", to: "storefront_orders#new", as: :basket
    post "basket/quote", to: "storefront_orders#quote", as: :basket_quote
    post "orders", to: "storefront_orders#create", as: :orders
    get "orders/:token", to: "storefront_orders#show", as: :order
    post "orders/:token/pay", to: "storefront_orders#pay", as: :order_pay
  end

  get "staff/payroll/:token", to: "staff_payroll#show", as: :staff_payroll
  post "staff/payroll/:token/verify", to: "staff_payroll#verify", as: :verify_staff_payroll
  delete "staff/payroll/:token", to: "staff_payroll#lock", as: :lock_staff_payroll

  namespace :admin do
    root "dashboard#index"

    # Distribution sales (AR / credit sales) — gated behind the ar_credit_sales feature.
    namespace :sales do
      resources :customer_invoices, only: %i[index new create show edit update] do
        get :customer_addresses, on: :collection
        get :customer_credit, on: :collection
        member do
          post :confirm
          post :approve_payment
          post :reject_payment
          post :withdraw_payments
          post :mark_dispatched
          post :complete_shipping
          patch :void
          patch :attach_payment_proof_image
          patch :update_shipping_proof
          get :print
        end
      end
      resources :payment_methods, controller: "payment_methods", except: %i[show]
      # The company's own Paymob account: card payment on the website.
      resource :paymob_account, only: %i[edit update] do
        post :check
      end
      resource :stage_access, only: %i[show update]
      resources :credit_notes, only: %i[index new create show edit update] do
        collection do
          get :invoice_search
          get :invoice_data
        end
        member do
          post :confirm
          patch :void
          get :print
        end
      end
      resources :price_tiers, except: %i[show]
      # Fixed-price product sets sold only whole on invoices (Bazzar).
      resources :bundles do
        member { delete :remove_image }
      end
      resources :shipping_companies
      resources :customer_statements, only: %i[index show]
      resources :leads do
        member do
          post :convert
          post :mark_lost
        end
        resources :lead_activities, only: %i[create]
      end
      resources :lead_reports, only: %i[index]
      # How the client base moves month to month (new, returning, lost...).
      resources :customer_insights, only: %i[index]
      # Every logged contact across customers / leads, by day and rep.
      resources :activities, only: %i[index]
      # The comment thread under one lead or customer activity (coaching).
      scope "activities/:activity_kind/:activity_id", constraints: { activity_kind: /lead|customer/ } do
        resources :activity_comments, only: %i[create update destroy], path: "comments"
        # Correcting a logged activity (edit/update) and its change history (show).
        resource :activity_revision, only: %i[show edit update], path: "revision"
      end
      # Customer tickets (complaints) — Bazzar slice G1.
      resources :tickets, only: %i[index show new create edit update destroy] do
        member do
          patch :change_status
          patch :reassign
        end
        resources :ticket_comments, only: %i[create]
      end
      # The public catalog website — gated on the `storefront` feature.
      resource :storefront, only: %i[show update] do
        get :qr_code, on: :member
      end
      # Baskets sent from the storefront, waiting for sales to convert or reject.
      resources :storefront_order_requests, path: "web-orders", param: :token, only: %i[index show] do
        member do
          post :convert
          post :reject
          post :retry_confirm
          post :refund
        end
      end
      # Keyed by the inventory category's id: the storefront row is created on
      # first save, so a category without one can still be edited.
      resources :storefront_categories, only: %i[index edit update]
      # The four fixed info pages, keyed by slot (about, contact, ...).
      resources :storefront_pages, only: %i[index edit update], param: :slot
      resources :storefront_sections, except: %i[show new] do
        member do
          patch :toggle
          patch :move
          delete :remove_logo
        end
        collection { patch :reorder }
      end
      resources :storefront_listings, except: %i[show] do
        collection do
          get :bulk_new
          post :bulk_create
        end
        member { delete :remove_image }
      end
      resources :reports, only: %i[index]
    end

    resources :categories do
      patch :reorder, on: :collection
    end
    resources :menu_items do
      scope module: :menu_items do
        resources :recipes, only: %i[create update destroy]
        resources :branches, only: %i[update]
        resource :standard_version, only: %i[update]
        resources :combination_recipes, only: %i[create edit destroy] do
          post :copy, on: :member
          resources :lines, only: %i[create update destroy], controller: "combination_recipe_lines"
        end
      end
    end
    resources :menu_promos, except: [:show]
    resources :cheapest_free_offers, except: [:show]
    resources :upsell_rules, except: [:show]
    resource :upsell_settings, only: [:update]
    resources :modifier_groups do
      collection { patch :reorder }
      resources :menu_items, only: %i[create update destroy], module: :modifier_groups
      resources :modifiers, except: %i[index show] do
        collection { patch :reorder }
        resources :modifier_recipes, only: %i[create destroy], module: :modifiers
      end
    end
    resources :combos
    resources :ticket_categories, except: %i[show]
    # The signed-in user's own assigned clients who are overdue or recently
    # lost (Customers > At risk). Before resources :customers so "at_risk" is
    # not read as a customer id.
    get "customers/at_risk", to: "customers/at_risk#index", as: :customers_at_risk
    # Duplicates that were merged into another customer (the Merged tab).
    get "customers/merged", to: "customers/merged#index", as: :customers_merged
    resources :customers do
      member do
        post :block
        post :unblock
        post :restore
        delete :destroy_permanently
        get :statement
      end
      resources :customer_activities, only: %i[create], module: :customers
      resource :merge, only: %i[new create], module: :customers
      # Remembered phones from the online menu's sign-in (CustomerDevice).
      resources :devices, only: %i[destroy], module: :customers
    end
    resources :users do
      member do
        get :statement
        patch :activate
        post :create_assigned_treasury
      end
      resources :payroll_adjustments, only: %i[create destroy], module: :users
      resource :retirement, only: %i[new create], module: :users
      resource :handover, only: %i[new create], module: :users
      resource :payroll_snapshot, only: %i[create destroy], module: :users
    end
    get "settings", to: "settings#index", as: :settings
    patch "settings", to: "settings#update"
    # The company's own WhatsApp sender and the public-menu sign-in switch.
    resource :whatsapp_account, only: %i[edit update] do
      patch :customer_sign_in
      post :test
    end
    get "reports", to: "reports#index", as: :reports
    resources :roles, except: %i[show]
    resources :tax_rates, only: %i[new create edit update destroy]
    resources :printers do
      member { post :test_print }
    end
    resources :workstations, except: [:show]
    resources :print_logs, only: [:index] do
      member do
        post :retry
        post :handle
      end
    end
    get "print_agent/test_payload/:printer_id", to: "print_agent#test_payload", as: :print_agent_test_payload
    get "print_debug", to: "print_debug#show", as: :print_debug
    resources :online_order_requests, path: "online-orders", only: %i[index show]
    resources :orders, only: %i[index show] do
      get :customer_search, on: :collection
      member do
        get :receipt
        post :void
        post :unlock_edit
        post :refund
        patch :change_payment_method
      end
    end

    resources :locations do
      get :qr_code, on: :member
      resources :menu_items, only: %i[index update], module: :locations do
        collection do
          post :bulk_update
        end
      end
      resources :ingredients, only: %i[index update destroy], module: :locations do
        collection { post :clear_stock }
      end
      resources :delivery_areas, except: [:show], module: :locations do
        collection do
          get :times
          patch :times, action: :update_times
          get :discounts
          patch :discounts, action: :update_discounts
        end
      end
      resource :merge, only: %i[new create], module: :locations
    end

    resources :notifications, only: [:index] do
      member do
        patch :mark_read
        patch :mark_unread
        get :open
      end
      collection do
        patch :mark_all_read
        get :badge
      end
    end
    resource :push_subscription, only: %i[create destroy]

    namespace :accounting do
      root to: "dashboard#index"

      resources :sales_reports, only: [:index]
      resources :order_notes, only: [:index]
      get "day_review", to: "day_review#index", as: :day_review
      resources :sales_performance, only: [:index]
      resources :delivery_area_reports, only: [:index]
      resources :stage_time_reports, only: [:index]
      resources :upsell_reports, only: [:index]
      resources :menu_funnels, only: [:index]
      resources :customer_insights, only: [:index]
      resources :pos_discounts, only: [:index]
      resources :food_costs, only: [:index]
      resources :menu_engineering, only: [:index]
      resources :menu_trends, only: [:index]
      resources :usage_reports, only: [:index]
      resources :ingredient_usage_reports, only: [:index]
      resources :category_analysis, only: [:index]
      resources :expense_categories do
        collection do
          patch :reorder
          get :merge
          post :merge, action: :perform_merge
        end
      end
      resources :expenses
      resources :income_categories do
        collection do
          patch :reorder
          get :merge
          post :merge, action: :perform_merge
        end
      end
      resources :incomes
      # A voucher is issued or voided, never edited — an amended one is a new
      # document with its own number.
      resources :vouchers do
        get :party_search, on: :collection
        get :party_balance, on: :collection
        get :print, on: :member
      end
      resources :discount_rules, except: [:show]
      resources :treasuries do
        member { post :adjust }
      end
      resources :treasury_transfers, only: %i[new create]
      resources :payment_method_treasuries, only: %i[index create destroy]
      resources :chart_of_accounts, only: [:index]
      resources :treasury_movements, only: [:index]
      resource :kpi_scorecard, only: [:show]
      resources :labour_cost_reports, only: [:index]
      resources :ledger_reports, only: [] do
        collection do
          get :trial_balance
          get :general_ledger
        end
      end
      resources :aging_reports, only: [] do
        collection do
          get :receivable
          get :payable
        end
      end
      resources :financial_statements, only: [] do
        collection do
          get  :profit_loss
          get  :profit_loss_by_branch
          get  :balance_sheet
          get  :cash_flow
          get  :profit_vs_cash
          get  :cash_flow_lines
          post :update_inventory_snapshot
        end
      end
      resources :journal_entries, only: %i[index show new create]
      resources :partners, only: %i[index show new create edit update] do
        member do
          get  :new_advance,    path: "advance/new"
          post :create_advance, path: "advance"
        end
      end
      get  "profit_distribution/new",  to: "partners#new_profit_distribution",    as: :new_profit_distribution
      post "profit_distribution",      to: "partners#create_profit_distribution",  as: :profit_distribution

      resources :loans, only: %i[index show new create edit update] do
        member do
          get  :new_disbursement,   path: "disbursement/new"
          post :create_disbursement, path: "disbursement"
          get  :new_opening_balance,   path: "opening_balance/new"
          post :create_opening_balance, path: "opening_balance"
          get  :new_repayment,      path: "repayment/new"
          post :create_repayment,   path: "repayment"
          get  :new_interest,       path: "interest/new"
          post :create_interest,    path: "interest"
        end
      end
      resources :fixed_assets do
        member { post :record_payment }
        member { patch :dispose }
      end
      resources :budgets, only: [:index] do
        collection { patch :update }
      end

      resources :shift_logs, only: %i[index show] do
        collection do
          post :clock_in
        end
        member do
          patch :clock_out
        end
      end

      get "attendance", to: "attendance#index"
      patch "attendance", to: "attendance#update"
      post "attendance/adjustment", to: "attendance#adjustment", as: :attendance_adjustment
      get "attendance/cell_history", to: "attendance#cell_history", as: :attendance_cell_history
      resources :late_penalties, only: %i[index destroy]

      get "payroll", to: "payroll#index"
      get "payroll/export", to: "payroll#export", as: :payroll_export
      get "monthly_payroll", to: "monthly_payroll#index"
      post "monthly_payroll/finalize_all", to: "monthly_payroll#finalize_all", as: :monthly_payroll_finalize_all
      post "monthly_payroll/pay_out", to: "monthly_payroll#pay_out", as: :monthly_payroll_pay_out
      get "monthly_payroll/export", to: "monthly_payroll#export", as: :monthly_payroll_export
      get "monthly_payroll/vouchers", to: "monthly_payroll#vouchers", as: :monthly_payroll_vouchers
      resources :staff_payments_reports, only: [:index]
      resources :staff_debts_reports, only: [:index]
      resources :shortage_moves_reports, only: [:index]

      resources :tax_reports, only: [:index]

      resources :cash_drawer, only: %i[index show], controller: "cash_drawer" do
        member do
          get :count
          patch :reconcile
          get :payments
          patch :attach_payments
          post :print_slip
          post :reopen
          post :waive_shortage
          post :unwaive_shortage
          post :reassign_shortage
        end
        # Paid-outs: added inline on the drawer page, edited on their own page.
        resources :paid_outs, only: %i[create edit update destroy], controller: "cash_drawer_paid_outs"
      end

      resource :digital_wallet_day_close, only: %i[show update], controller: "digital_wallet_day_closes"

      resources :business_days, only: [:index] do
        collection do
          patch :update_defaults
          post :advance
          post :advance_all
        end
      end
      patch "business_days/:location_id", to: "business_days#update", as: :business_day

      resources :audit_log, only: [:index], controller: "audit_log"

      resources :integrations, only: [:index] do
        collection do
          get "connect/:provider", action: :connect, as: :connect
          get "callback/:provider", action: :callback, as: :callback
        end
        member do
          post :sync
          delete :disconnect
        end
      end
    end

    namespace :inventory do
      resources :units
      resources :unit_conversions, only: %i[index] do
        collection { patch :bulk_update }
      end
      resources :batch_price_checks, only: %i[index] do
        collection { post :fix }
      end
      resource :running_average_switch, only: %i[show create destroy]
      resources :units_setup, only: %i[index create]
      # Product variants (shades, sizes): families of products, their options,
      # saved value lists, and the page that groups existing products.
      resources :product_families do
        member do
          post :generate
          patch :prices
        end
        resources :options, controller: "product_family_options", only: %i[create update destroy] do
          member { delete "values/:value_id", action: :destroy_value, as: :value }
        end
        resources :variants, controller: "product_family_variants", only: %i[create update destroy]
      end
      resources :option_presets, except: %i[show]
      resources :variant_grouping, only: %i[index create]
      resources :ingredient_availabilities, only: %i[index] do
        collection { patch :bulk_update }
      end
      resources :ingredient_categories do
        member { get :count_sheet }
        collection { patch :reorder }
      end
      resources :ingredients do
        member do
          post :adjust
          get :adjustments
          get :batches
          post :sync_cost_from_batches
          post :use_rate_change_cost
          patch :toggle_active
        end
        collection do
          get :low_stock
          get :setup_issues
          get :service_candidates
        end
        resources :supplier_ingredients, only: %i[create update destroy]
        resource :consolidation, only: %i[new create], controller: "ingredient_consolidations"
      end
      resources :suppliers do
        member do
          get :purchase_request
          get :count_sheet
          get :statement
        end
      end
      resources :vendor_invoices, only: %i[index show new create edit update] do
        member do
          get :export
          post :mark_historical
          delete :mark_historical, action: :unmark_historical
          post :receive
          patch :void
          patch :attach_invoice_image
        end
      end
      resources :vendor_credit_notes, only: %i[index show new create] do
        member do
          post :confirm
          patch :void
        end
      end
      resources :stock_takes, only: %i[index show new create update] do
        post :quick_count, on: :collection
        member do
          post :complete
          post :cancel
          get :count_sheet
        end
      end
      resources :stock_transfers, only: %i[index show new create edit update destroy] do
        member do
          get :duplicate
          post :submit
          post :send_transfer
          post :confirm_receipt
          post :close_short
          post :cancel
          post :void_shipment
          post :revert_shipment
        end
      end
      resources :stock_transfer_templates do
        member { post :duplicate }
      end
      resources :manufacturing_templates do
        collection do
          patch :reorder
          get :print_all
        end
        member do
          get :print
          post :duplicate
        end
        resources :lines, only: %i[create destroy], controller: "manufacturing_template_lines"
      end
      resources :import_shipments, only: %i[index new create show] do
        member do
          post :add_cost
          delete :remove_cost
          post :attach_invoice
          delete :detach_invoice
          post :finalize
        end
      end
      resources :manufacturing_runs, only: %i[index show new create] do
        member { post :reverse }
      end
      namespace :reports do
        get :movements
        get :valuation
        get :variance
        get :transfer_trends
        get :vendor_basket
        get :vendor_purchases_summary
        get :item_card
        get :count_history
        get :adjustments
        get :stock_levels
        get :stagnant_items
        get :turnover
      end
    end
  end

  require "sidekiq/web"
  authenticate :user, ->(u) { u.owner? } do
    mount Sidekiq::Web => "/sidekiq"
  end
end
