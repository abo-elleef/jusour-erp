# This file is auto-generated from the current state of the database. Instead
# of editing this file, please use the migrations feature of Active Record to
# incrementally modify your database, and then regenerate this schema definition.
#
# This file is the source Rails uses to define your schema when running `bin/rails
# db:schema:load`. When creating a new database, `bin/rails db:schema:load` tends to
# be faster and is potentially less error prone than running all of your
# migrations from scratch. Old migrations may fail to apply correctly if those
# migrations use external dependencies or application code.
#
# It's strongly recommended that you check this file into your version control system.

ActiveRecord::Schema[7.1].define(version: 2026_12_29_000538) do
  # These are extensions that must be enabled in order to support this database
  enable_extension "pgcrypto"
  enable_extension "plpgsql"

  create_table "accounting_integrations", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.string "provider", null: false
    t.string "status", default: "disconnected", null: false
    t.text "access_token_encrypted"
    t.text "refresh_token_encrypted"
    t.datetime "token_expires_at"
    t.string "realm_id"
    t.jsonb "account_mapping", default: {}, null: false
    t.datetime "last_synced_at"
    t.text "last_error"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.uuid "company_id", null: false
    t.index ["company_id", "provider"], name: "index_accounting_integrations_on_company_id_and_provider", unique: true
    t.index ["company_id"], name: "index_accounting_integrations_on_company_id"
  end

  create_table "action_text_rich_texts", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.string "name", null: false
    t.text "body"
    t.string "record_type", null: false
    t.uuid "record_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["record_type", "record_id", "name"], name: "index_action_text_rich_texts_uniqueness", unique: true
  end

  create_table "active_storage_attachments", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.string "name", null: false
    t.string "record_type", null: false
    t.uuid "record_id", null: false
    t.uuid "blob_id", null: false
    t.datetime "created_at", null: false
    t.index ["blob_id"], name: "index_active_storage_attachments_on_blob_id"
    t.index ["record_type", "record_id", "name", "blob_id"], name: "index_active_storage_attachments_uniqueness", unique: true
  end

  create_table "active_storage_blobs", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.string "key", null: false
    t.string "filename", null: false
    t.string "content_type"
    t.text "metadata"
    t.string "service_name", null: false
    t.bigint "byte_size", null: false
    t.string "checksum"
    t.datetime "created_at", null: false
    t.index ["key"], name: "index_active_storage_blobs_on_key", unique: true
  end

  create_table "active_storage_variant_records", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "blob_id", null: false
    t.string "variation_digest", null: false
    t.index ["blob_id", "variation_digest"], name: "index_active_storage_variant_records_uniqueness", unique: true
  end

  create_table "activity_comments", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.string "commentable_type", null: false
    t.uuid "commentable_id", null: false
    t.uuid "user_id", null: false
    t.text "body", null: false
    t.datetime "edited_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["commentable_type", "commentable_id", "created_at"], name: "index_activity_comments_on_commentable_and_created_at"
    t.index ["user_id"], name: "index_activity_comments_on_user_id"
  end

  create_table "attendance_statuses", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "company_id", null: false
    t.string "code", null: false
    t.string "symbol", null: false
    t.string "label", null: false
    t.decimal "paid_fraction", precision: 4, scale: 2, default: "1.0", null: false
    t.decimal "penalty_days", precision: 4, scale: 2, default: "0.0", null: false
    t.string "color"
    t.integer "position", default: 0, null: false
    t.boolean "active", default: true, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.decimal "bonus_days", precision: 4, scale: 2, default: "0.0", null: false
    t.index ["company_id", "code"], name: "index_attendance_statuses_on_company_id_and_code", unique: true
    t.index ["company_id", "symbol"], name: "index_attendance_statuses_on_company_id_and_symbol", unique: true
    t.index ["company_id"], name: "index_attendance_statuses_on_company_id"
  end

  create_table "audit_log_entries", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "user_id"
    t.string "action", null: false
    t.string "record_type", null: false
    t.uuid "record_id", null: false
    t.jsonb "changes_snapshot", default: {}, null: false
    t.string "ip_address"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.uuid "company_id", null: false
    t.index ["action"], name: "index_audit_log_entries_on_action"
    t.index ["company_id"], name: "index_audit_log_entries_on_company_id"
    t.index ["created_at"], name: "index_audit_log_entries_on_created_at"
    t.index ["record_type", "record_id"], name: "index_audit_log_entries_on_record_type_and_record_id"
    t.index ["user_id"], name: "index_audit_log_entries_on_user_id"
  end

  create_table "audits", force: :cascade do |t|
    t.uuid "auditable_id"
    t.string "auditable_type"
    t.uuid "associated_id"
    t.string "associated_type"
    t.uuid "user_id"
    t.string "user_type"
    t.string "username"
    t.string "action"
    t.jsonb "audited_changes"
    t.integer "version", default: 0
    t.string "comment"
    t.string "remote_address"
    t.string "request_uuid"
    t.datetime "created_at"
    t.uuid "company_id"
    t.index ["associated_type", "associated_id"], name: "associated_index"
    t.index ["auditable_type", "auditable_id", "version"], name: "auditable_index"
    t.index ["company_id", "created_at"], name: "index_audits_on_company_id_and_created_at"
    t.index ["created_at"], name: "index_audits_on_created_at"
    t.index ["request_uuid"], name: "index_audits_on_request_uuid"
    t.index ["user_id", "user_type"], name: "user_index"
  end

  create_table "budgets", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "expense_category_id", null: false
    t.integer "year", null: false
    t.integer "month", null: false
    t.integer "amount_cents", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.uuid "company_id", null: false
    t.index ["company_id"], name: "index_budgets_on_company_id"
    t.index ["expense_category_id", "year", "month"], name: "index_budgets_on_expense_category_id_and_year_and_month", unique: true
    t.index ["expense_category_id"], name: "index_budgets_on_expense_category_id"
  end

  create_table "bundle_items", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "bundle_id", null: false
    t.uuid "ingredient_id"
    t.integer "quantity", default: 1, null: false
    t.integer "position", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.uuid "product_family_id"
    t.index ["bundle_id"], name: "index_bundle_items_on_bundle_id"
    t.index ["ingredient_id"], name: "index_bundle_items_on_ingredient_id"
    t.index ["product_family_id"], name: "index_bundle_items_on_product_family_id"
    t.check_constraint "(ingredient_id IS NULL) <> (product_family_id IS NULL)", name: "bundle_items_one_target"
  end

  create_table "bundles", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "company_id", null: false
    t.string "name", null: false
    t.string "name_ar", default: "", null: false
    t.text "description", default: "", null: false
    t.bigint "price_cents", default: 0, null: false
    t.boolean "active", default: true, null: false
    t.date "starts_on"
    t.date "ends_on"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.boolean "storefront_published", default: false, null: false
    t.string "slug"
    t.text "description_ar", default: "", null: false
    t.index ["company_id", "name"], name: "index_bundles_on_company_id_and_name", unique: true
    t.index ["company_id", "slug"], name: "index_bundles_on_company_id_and_slug", unique: true, where: "(slug IS NOT NULL)"
    t.index ["company_id"], name: "index_bundles_on_company_id"
  end

  create_table "cash_drawer_sessions", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "user_id", null: false
    t.date "session_date", null: false
    t.integer "opening_float_cents", default: 0, null: false
    t.integer "expected_cash_cents"
    t.integer "counted_cash_cents"
    t.integer "variance_cents"
    t.string "status", default: "open", null: false
    t.text "notes"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.uuid "treasury_id"
    t.uuid "location_id"
    t.uuid "company_id", null: false
    t.uuid "float_source_treasury_id"
    t.uuid "deposit_treasury_id"
    t.boolean "variance_documented", default: false, null: false
    t.uuid "shortage_voucher_id"
    t.datetime "shortage_waived_at"
    t.uuid "shortage_waived_by_id"
    t.datetime "closed_at"
    t.uuid "closed_by_id"
    t.uuid "shortage_charged_to_id"
    t.index ["closed_by_id"], name: "index_cash_drawer_sessions_on_closed_by_id"
    t.index ["company_id"], name: "index_cash_drawer_sessions_on_company_id"
    t.index ["deposit_treasury_id"], name: "index_cash_drawer_sessions_on_deposit_treasury_id"
    t.index ["float_source_treasury_id"], name: "index_cash_drawer_sessions_on_float_source_treasury_id"
    t.index ["location_id"], name: "index_cash_drawer_sessions_on_location_id"
    t.index ["shortage_charged_to_id"], name: "index_cash_drawer_sessions_on_shortage_charged_to_id"
    t.index ["shortage_voucher_id"], name: "index_cash_drawer_sessions_on_shortage_voucher_id"
    t.index ["shortage_waived_by_id"], name: "index_cash_drawer_sessions_on_shortage_waived_by_id"
    t.index ["treasury_id"], name: "index_cash_drawer_sessions_on_treasury_id"
    t.index ["user_id"], name: "index_cash_drawer_sessions_on_user_id"
  end

  create_table "categories", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.string "name", null: false
    t.integer "position"
    t.boolean "active", default: true, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.uuid "company_id", null: false
    t.string "code", null: false
    t.string "menu_visibility", default: "both", null: false
    t.index "company_id, lower((code)::text)", name: "index_categories_on_company_and_lower_code", unique: true
    t.index ["company_id", "name"], name: "index_categories_on_company_id_and_name", unique: true
    t.index ["company_id"], name: "index_categories_on_company_id"
    t.index ["position"], name: "index_categories_on_position"
    t.check_constraint "menu_visibility::text = ANY (ARRAY['both'::character varying::text, 'pos'::character varying::text, 'public'::character varying::text])", name: "categories_menu_visibility_check"
  end

  create_table "cheapest_free_offers", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "company_id", null: false
    t.uuid "location_id"
    t.string "name", null: false
    t.integer "set_size", default: 3, null: false
    t.uuid "category_ids", default: [], null: false, array: true
    t.uuid "excluded_menu_item_ids", default: [], null: false, array: true
    t.datetime "starts_at", null: false
    t.datetime "ends_at", null: false
    t.boolean "active", default: true, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.integer "discount_percent", default: 100, null: false
    t.index ["company_id", "starts_at", "ends_at"], name: "idx_on_company_id_starts_at_ends_at_f4a1fc0d00"
    t.index ["company_id"], name: "index_cheapest_free_offers_on_company_id"
    t.index ["location_id"], name: "index_cheapest_free_offers_on_location_id"
  end

  create_table "combination_recipe_lines", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "company_id", null: false
    t.uuid "combination_recipe_id", null: false
    t.uuid "ingredient_id", null: false
    t.decimal "quantity", precision: 16, scale: 4, null: false
    t.uuid "unit_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["combination_recipe_id", "ingredient_id"], name: "index_combination_recipe_lines_on_recipe_and_ingredient", unique: true
    t.index ["company_id"], name: "index_combination_recipe_lines_on_company_id"
    t.index ["ingredient_id"], name: "index_combination_recipe_lines_on_ingredient_id"
    t.index ["unit_id"], name: "index_combination_recipe_lines_on_unit_id"
  end

  create_table "combination_recipes", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "company_id", null: false
    t.uuid "menu_item_id", null: false
    t.uuid "modifier_ids", default: [], null: false, array: true
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["company_id"], name: "index_combination_recipes_on_company_id"
    t.index ["menu_item_id", "modifier_ids"], name: "index_combination_recipes_on_menu_item_id_and_modifier_ids", unique: true
  end

  create_table "combo_items", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "combo_id", null: false
    t.uuid "menu_item_id", null: false
    t.integer "quantity", default: 1, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["combo_id"], name: "index_combo_items_on_combo_id"
    t.index ["menu_item_id"], name: "index_combo_items_on_menu_item_id"
  end

  create_table "combos", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.string "name", null: false
    t.text "description"
    t.integer "price_cents", null: false
    t.boolean "active", default: true, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.uuid "company_id", null: false
    t.datetime "starts_at"
    t.datetime "ends_at"
    t.boolean "highlight", default: false, null: false
    t.index ["company_id"], name: "index_combos_on_company_id"
  end

  create_table "companies", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.string "name", null: false
    t.string "slug", null: false
    t.string "timezone", default: "UTC", null: false
    t.string "currency", default: "USD", null: false
    t.string "locale", default: "en", null: false
    t.boolean "active", default: true, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "business_type", default: "restaurant", null: false
    t.jsonb "feature_overrides", default: {}, null: false
    t.date "paid_until"
    t.string "plan_name"
    t.date "day_summary_sent_on"
    t.boolean "direct_stock_transfers", default: false, null: false
    t.boolean "exact_stock_transfers", default: false, null: false
    t.string "menu_domain"
    t.string "google_site_verification"
    t.index "lower((menu_domain)::text)", name: "index_companies_on_lower_menu_domain", unique: true, where: "(menu_domain IS NOT NULL)"
    t.index ["paid_until"], name: "index_companies_on_paid_until"
    t.index ["slug"], name: "index_companies_on_slug", unique: true
  end

  create_table "company_settings", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "company_id", null: false
    t.integer "loyalty_earn_rate", default: 1, null: false
    t.integer "loyalty_redeem_threshold", default: 100, null: false
    t.integer "loyalty_redeem_value_cents", default: 500, null: false
    t.string "restaurant_name"
    t.string "print_routing", default: "client", null: false
    t.integer "print_agent_port", default: 9310, null: false
    t.string "print_agent_token", default: "", null: false
    t.string "print_encoding", default: "utf-8", null: false
    t.integer "print_code_page", default: 22, null: false
    t.string "arabic_font_path", default: "", null: false
    t.string "receipt_logo_url", default: "", null: false
    t.text "receipt_footer_text", default: "", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.integer "business_day_start_hour", default: 6, null: false
    t.string "business_day_mode", default: "automatic", null: false
    t.boolean "restrict_stock_transfers_to_source", default: true, null: false
    t.boolean "allow_fractional_sales_quantities", default: false, null: false
    t.string "drawer_close_mode", default: "documented", null: false
    t.decimal "pos_discount_max_percent", precision: 5, scale: 2, default: "0.0", null: false
    t.integer "pos_discount_rounding_cents", default: 0, null: false
    t.boolean "pos_discount_enabled", default: false, null: false
    t.string "pos_discount_rounding_direction", default: "down", null: false
    t.jsonb "notification_levels", default: {}, null: false
    t.boolean "require_eleven_digit_phones", default: false, null: false
    t.integer "lead_first_follow_up_days", default: 1
    t.integer "lead_follow_up_every_days", default: 3
    t.integer "payroll_days_base", default: 30, null: false
    t.integer "max_off_days_per_month", default: 0, null: false
    t.boolean "ingredient_cost_from_average", default: false, null: false
    t.datetime "ingredient_cost_from_average_at"
    t.integer "customer_follow_up_every_days", default: 30
    t.boolean "upsell_pos_enabled", default: true, null: false
    t.boolean "upsell_call_center_enabled", default: true, null: false
    t.boolean "upsell_online_enabled", default: true, null: false
    t.integer "upsell_max_shown", default: 4, null: false
    t.string "upsell_pos_trigger", default: "both", null: false
    t.string "app_name", default: "", null: false
    t.boolean "customer_sign_in", default: false, null: false
    t.integer "online_prep_min_minutes"
    t.integer "online_prep_max_minutes"
    t.index ["company_id"], name: "index_company_settings_on_company_id", unique: true
  end

  create_table "credit_note_bundles", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "credit_note_id", null: false
    t.uuid "customer_invoice_bundle_id", null: false
    t.integer "quantity", default: 1, null: false
    t.string "name", null: false
    t.integer "position", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.jsonb "variant_picks", default: {}, null: false
    t.index ["credit_note_id"], name: "index_credit_note_bundles_on_credit_note_id"
    t.index ["customer_invoice_bundle_id"], name: "index_credit_note_bundles_on_customer_invoice_bundle_id"
  end

  create_table "credit_note_lines", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "credit_note_id", null: false
    t.uuid "ingredient_id", null: false
    t.uuid "unit_id"
    t.decimal "quantity", precision: 15, scale: 3, null: false
    t.bigint "unit_price_cents", default: 0, null: false
    t.bigint "line_total_cents", default: 0, null: false
    t.integer "position", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.uuid "credit_note_bundle_id"
    t.index ["credit_note_bundle_id"], name: "index_credit_note_lines_on_credit_note_bundle_id"
    t.index ["credit_note_id"], name: "index_credit_note_lines_on_credit_note_id"
    t.index ["ingredient_id"], name: "index_credit_note_lines_on_ingredient_id"
  end

  create_table "credit_notes", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "company_id", null: false
    t.uuid "customer_id", null: false
    t.uuid "user_id", null: false
    t.uuid "location_id", null: false
    t.uuid "customer_invoice_id"
    t.string "credit_note_number", null: false
    t.date "credit_note_date", null: false
    t.string "status", default: "draft", null: false
    t.boolean "restock", default: true, null: false
    t.bigint "total_cents", default: 0, null: false
    t.datetime "confirmed_at"
    t.text "notes"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "legacy_number"
    t.index ["company_id", "credit_note_number"], name: "index_credit_notes_on_company_id_and_credit_note_number", unique: true
    t.index ["company_id", "legacy_number"], name: "index_credit_notes_on_company_id_and_legacy_number", unique: true, where: "(legacy_number IS NOT NULL)"
    t.index ["company_id"], name: "index_credit_notes_on_company_id"
    t.index ["customer_id"], name: "index_credit_notes_on_customer_id"
    t.index ["customer_invoice_id"], name: "index_credit_notes_on_customer_invoice_id"
    t.index ["location_id"], name: "index_credit_notes_on_location_id"
    t.index ["user_id"], name: "index_credit_notes_on_user_id"
  end

  create_table "customer_activities", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "customer_id", null: false
    t.uuid "user_id"
    t.string "activity_type", null: false
    t.text "note"
    t.datetime "occurred_at", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.uuid "ticket_id"
    t.date "next_follow_up_on"
    t.string "outcome"
    t.string "lost_reason"
    t.datetime "edited_at"
    t.index ["customer_id", "activity_type", "occurred_at"], name: "index_customer_activities_on_customer_type_occurred"
    t.index ["customer_id", "occurred_at"], name: "index_customer_activities_on_customer_id_and_occurred_at"
    t.index ["customer_id"], name: "index_customer_activities_on_customer_id"
    t.index ["occurred_at"], name: "index_customer_activities_on_occurred_at"
    t.index ["ticket_id"], name: "index_customer_activities_on_ticket_id"
    t.index ["user_id"], name: "index_customer_activities_on_user_id"
  end

  create_table "customer_addresses", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "customer_id", null: false
    t.string "label"
    t.text "address", null: false
    t.boolean "is_default", default: false, null: false
    t.integer "position", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["customer_id"], name: "index_customer_addresses_on_customer_id"
  end

  create_table "customer_devices", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "company_id", null: false
    t.uuid "customer_id", null: false
    t.string "phone", null: false
    t.string "token_digest", null: false
    t.string "user_agent"
    t.datetime "last_seen_at", null: false
    t.datetime "expires_at", null: false
    t.datetime "signed_out_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["company_id", "customer_id"], name: "index_customer_devices_on_company_id_and_customer_id"
    t.index ["token_digest"], name: "index_customer_devices_on_token_digest", unique: true
  end

  create_table "customer_invoice_bundles", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "customer_invoice_id", null: false
    t.uuid "bundle_id", null: false
    t.integer "quantity", default: 1, null: false
    t.string "name", null: false
    t.bigint "unit_price_cents", default: 0, null: false
    t.integer "position", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.jsonb "variant_picks", default: {}, null: false
    t.index ["bundle_id"], name: "index_customer_invoice_bundles_on_bundle_id"
    t.index ["customer_invoice_id"], name: "index_customer_invoice_bundles_on_customer_invoice_id"
  end

  create_table "customer_invoice_lines", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "customer_invoice_id", null: false
    t.uuid "ingredient_id", null: false
    t.uuid "unit_id"
    t.decimal "quantity", precision: 15, scale: 3, null: false
    t.bigint "unit_price_cents", default: 0, null: false
    t.bigint "line_total_cents", default: 0, null: false
    t.integer "position", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "list_price_cents"
    t.boolean "price_overridden", default: false, null: false
    t.uuid "customer_invoice_bundle_id"
    t.bigint "discount_share_cents", default: 0, null: false
    t.uuid "bundle_family_id"
    t.index ["bundle_family_id"], name: "index_customer_invoice_lines_on_bundle_family_id"
    t.index ["customer_invoice_bundle_id"], name: "index_customer_invoice_lines_on_customer_invoice_bundle_id"
    t.index ["customer_invoice_id"], name: "index_customer_invoice_lines_on_customer_invoice_id"
    t.index ["ingredient_id"], name: "index_customer_invoice_lines_on_ingredient_id"
  end

  create_table "customer_invoice_payments", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "company_id", null: false
    t.uuid "customer_invoice_id", null: false
    t.uuid "sales_payment_method_id"
    t.uuid "voucher_id"
    t.uuid "received_by_id"
    t.uuid "rejected_by_id"
    t.string "payment_method", null: false
    t.string "status", default: "draft", null: false
    t.bigint "amount_cents", null: false
    t.datetime "received_at"
    t.datetime "rejected_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["company_id", "status"], name: "index_customer_invoice_payments_on_company_id_and_status"
    t.index ["company_id"], name: "index_customer_invoice_payments_on_company_id"
    t.index ["customer_invoice_id"], name: "index_customer_invoice_payments_on_customer_invoice_id"
    t.index ["received_by_id"], name: "index_customer_invoice_payments_on_received_by_id"
    t.index ["rejected_by_id"], name: "index_customer_invoice_payments_on_rejected_by_id"
    t.index ["sales_payment_method_id"], name: "index_customer_invoice_payments_on_sales_payment_method_id"
    t.index ["voucher_id"], name: "index_customer_invoice_payments_on_voucher_id", unique: true
    t.check_constraint "amount_cents > 0", name: "customer_invoice_payments_amount_positive"
  end

  create_table "customer_invoices", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "company_id", null: false
    t.uuid "customer_id", null: false
    t.uuid "user_id", null: false
    t.uuid "location_id", null: false
    t.string "invoice_number", null: false
    t.date "invoice_date", null: false
    t.string "status", default: "draft", null: false
    t.string "payment_status", default: "unpaid", null: false
    t.bigint "total_cents", default: 0, null: false
    t.bigint "amount_paid_cents", default: 0, null: false
    t.datetime "confirmed_at"
    t.text "notes"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.uuid "salesperson_id"
    t.string "legacy_number"
    t.uuid "treasury_id"
    t.string "payment_method", default: "on_account", null: false
    t.string "fulfillment_method", default: "pickup", null: false
    t.uuid "shipping_company_id"
    t.datetime "dispatched_at"
    t.uuid "sales_payment_method_id"
    t.integer "delivery_fee_cents", default: 0, null: false
    t.integer "standard_delivery_fee_cents", default: 0, null: false
    t.string "shipping_status"
    t.datetime "shipping_completed_at"
    t.uuid "shipping_completed_by_id"
    t.string "shipping_tracking_number"
    t.datetime "voided_at"
    t.uuid "voided_by_id"
    t.text "void_reason"
    t.text "delivery_address"
    t.string "discount_type"
    t.decimal "discount_percent", precision: 5, scale: 2
    t.bigint "discount_amount_cents", default: 0, null: false
    t.bigint "discount_cents", default: 0, null: false
    t.text "discount_notes"
    t.uuid "submission_token"
    t.boolean "use_customer_credit", default: false, null: false
    t.bigint "customer_credit_cents", default: 0, null: false
    t.index ["company_id", "fulfillment_method"], name: "index_customer_invoices_on_company_id_and_fulfillment_method"
    t.index ["company_id", "invoice_number"], name: "index_customer_invoices_on_company_id_and_invoice_number", unique: true
    t.index ["company_id", "legacy_number"], name: "index_customer_invoices_on_company_id_and_legacy_number", unique: true, where: "(legacy_number IS NOT NULL)"
    t.index ["company_id", "payment_method"], name: "index_customer_invoices_on_company_id_and_payment_method"
    t.index ["company_id", "shipping_status"], name: "index_customer_invoices_on_company_id_and_shipping_status"
    t.index ["company_id", "status"], name: "index_customer_invoices_on_company_id_and_status"
    t.index ["company_id", "submission_token"], name: "index_customer_invoices_on_company_id_and_submission_token", unique: true, where: "(submission_token IS NOT NULL)"
    t.index ["company_id"], name: "index_customer_invoices_on_company_id"
    t.index ["customer_id", "invoice_date"], name: "index_customer_invoices_realized_on_customer_and_date", where: "((status)::text = ANY (ARRAY[('confirmed'::character varying)::text, ('historical'::character varying)::text]))"
    t.index ["customer_id"], name: "index_customer_invoices_on_customer_id"
    t.index ["location_id"], name: "index_customer_invoices_on_location_id"
    t.index ["sales_payment_method_id"], name: "index_customer_invoices_on_sales_payment_method_id"
    t.index ["salesperson_id"], name: "index_customer_invoices_on_salesperson_id"
    t.index ["shipping_company_id"], name: "index_customer_invoices_on_shipping_company_id"
    t.index ["shipping_completed_by_id"], name: "index_customer_invoices_on_shipping_completed_by_id"
    t.index ["treasury_id"], name: "index_customer_invoices_on_treasury_id"
    t.index ["user_id"], name: "index_customer_invoices_on_user_id"
    t.index ["voided_by_id"], name: "index_customer_invoices_on_voided_by_id"
  end

  create_table "customer_phone_codes", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "company_id", null: false
    t.string "phone", null: false
    t.string "code_digest", null: false
    t.datetime "expires_at", null: false
    t.integer "attempts", default: 0, null: false
    t.datetime "consumed_at"
    t.string "sender", null: false
    t.string "locale"
    t.string "ip"
    t.string "user_agent"
    t.string "whatsapp_message_id"
    t.datetime "sent_at"
    t.string "send_error"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["company_id", "created_at"], name: "index_customer_phone_codes_on_company_id_and_created_at"
    t.index ["company_id", "phone", "created_at"], name: "idx_on_company_id_phone_created_at_535530033d"
    t.index ["ip", "created_at"], name: "index_customer_phone_codes_on_ip_and_created_at"
  end

  create_table "customers", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.string "name"
    t.string "email"
    t.string "phone"
    t.integer "loyalty_points", default: 0, null: false
    t.integer "total_spent_cents", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "phone_secondary"
    t.uuid "company_id", null: false
    t.text "notes"
    t.string "legacy_code"
    t.uuid "treasury_id"
    t.string "customer_type", default: "regular", null: false
    t.uuid "price_tier_id"
    t.decimal "discount_override_percent", precision: 5, scale: 2
    t.bigint "credit_warning_limit_cents"
    t.bigint "credit_hard_limit_cents"
    t.integer "credit_terms_days"
    t.text "standing_note"
    t.uuid "originating_lead_id"
    t.datetime "blocked_at"
    t.text "blocked_reason"
    t.uuid "blocked_by_id"
    t.uuid "assigned_user_id"
    t.date "next_follow_up_at"
    t.uuid "merged_into_id"
    t.uuid "merged_by_id"
    t.datetime "merged_at"
    t.datetime "deleted_at"
    t.uuid "deleted_by_id"
    t.datetime "phone_verified_at"
    t.index ["assigned_user_id"], name: "index_customers_on_assigned_user_id"
    t.index ["blocked_by_id"], name: "index_customers_on_blocked_by_id"
    t.index ["company_id", "assigned_user_id", "next_follow_up_at"], name: "index_customers_on_company_rep_follow_up"
    t.index ["company_id", "deleted_at"], name: "index_customers_deleted_on_company", where: "(deleted_at IS NOT NULL)"
    t.index ["company_id", "email"], name: "index_customers_on_company_id_and_email", unique: true, where: "((email IS NOT NULL) AND ((email)::text <> ''::text))"
    t.index ["company_id", "legacy_code"], name: "index_customers_on_company_id_and_legacy_code", where: "((legacy_code IS NOT NULL) AND ((legacy_code)::text <> ''::text))"
    t.index ["company_id", "phone"], name: "index_customers_on_company_id_and_phone", unique: true, where: "((phone IS NOT NULL) AND ((phone)::text <> ''::text))"
    t.index ["company_id", "phone_secondary"], name: "index_customers_on_company_id_and_phone_secondary", unique: true, where: "(phone_secondary IS NOT NULL)"
    t.index ["company_id"], name: "index_customers_on_company_id"
    t.index ["deleted_by_id"], name: "index_customers_on_deleted_by_id"
    t.index ["merged_into_id"], name: "index_customers_on_merged_into_id"
    t.index ["originating_lead_id"], name: "index_customers_on_originating_lead_id"
    t.index ["price_tier_id"], name: "index_customers_on_price_tier_id"
    t.index ["treasury_id"], name: "index_customers_on_treasury_id"
  end

  create_table "delivery_areas", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "company_id", null: false
    t.uuid "location_id", null: false
    t.string "name", null: false
    t.string "name_ar"
    t.integer "fee_cents", default: 0, null: false
    t.boolean "active", default: true, null: false
    t.integer "position", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.uuid "shipping_company_id"
    t.integer "delivery_minutes"
    t.string "discount_type"
    t.decimal "discount_value", precision: 10, scale: 2
    t.datetime "discount_starts_at"
    t.datetime "discount_ends_at"
    t.index ["company_id"], name: "index_delivery_areas_on_company_id"
    t.index ["location_id", "position"], name: "index_delivery_areas_on_location_id_and_position"
    t.index ["location_id"], name: "index_delivery_areas_on_location_id"
    t.index ["shipping_company_id"], name: "index_delivery_areas_on_shipping_company_id"
  end

  create_table "digital_wallet_day_closes", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "company_id", null: false
    t.date "business_date", null: false
    t.integer "instapay_statement_cents", default: 0, null: false
    t.integer "vodafone_cash_statement_cents", default: 0, null: false
    t.text "notes"
    t.uuid "recorded_by_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.uuid "location_id"
    t.index ["company_id", "business_date", "location_id"], name: "index_digital_wallet_day_closes_on_company_date_location", unique: true
    t.index ["company_id"], name: "index_digital_wallet_day_closes_on_company_id"
    t.index ["location_id"], name: "index_digital_wallet_day_closes_on_location_id"
    t.index ["recorded_by_id"], name: "index_digital_wallet_day_closes_on_recorded_by_id"
  end

  create_table "discount_rules", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.string "name", null: false
    t.string "code"
    t.string "discount_type", null: false
    t.decimal "discount_value", precision: 10, scale: 2, null: false
    t.integer "minimum_order_cents", default: 0, null: false
    t.string "applies_to", default: "order", null: false
    t.uuid "applies_to_id"
    t.boolean "active", default: true, null: false
    t.datetime "expires_at"
    t.integer "uses_remaining"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.uuid "company_id", null: false
    t.index ["active"], name: "index_discount_rules_on_active"
    t.index ["company_id", "code"], name: "index_discount_rules_on_company_id_and_code", unique: true, where: "(code IS NOT NULL)"
    t.index ["company_id"], name: "index_discount_rules_on_company_id"
  end

  create_table "drawer_shortage_reassignments", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "company_id", null: false
    t.uuid "cash_drawer_session_id", null: false
    t.uuid "from_user_id", null: false
    t.uuid "to_user_id", null: false
    t.uuid "reassigned_by_id", null: false
    t.uuid "old_voucher_id"
    t.uuid "new_voucher_id"
    t.integer "amount_cents", null: false
    t.text "reason", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["cash_drawer_session_id"], name: "index_drawer_shortage_reassignments_on_cash_drawer_session_id"
    t.index ["company_id", "created_at"], name: "idx_on_company_id_created_at_d0fc73ecc2"
    t.index ["company_id"], name: "index_drawer_shortage_reassignments_on_company_id"
    t.index ["from_user_id"], name: "index_drawer_shortage_reassignments_on_from_user_id"
    t.index ["new_voucher_id"], name: "index_drawer_shortage_reassignments_on_new_voucher_id"
    t.index ["old_voucher_id"], name: "index_drawer_shortage_reassignments_on_old_voucher_id"
    t.index ["reassigned_by_id"], name: "index_drawer_shortage_reassignments_on_reassigned_by_id"
    t.index ["to_user_id"], name: "index_drawer_shortage_reassignments_on_to_user_id"
  end

  create_table "expense_categories", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.string "name", null: false
    t.string "category_type", null: false
    t.boolean "system_managed", default: false, null: false
    t.integer "position", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.uuid "company_id", null: false
    t.integer "account_code", null: false
    t.boolean "requires_location", default: false, null: false
    t.index ["company_id", "account_code"], name: "index_expense_categories_on_company_id_and_account_code", unique: true
    t.index ["company_id", "name"], name: "index_expense_categories_on_company_id_and_name", unique: true
    t.index ["company_id"], name: "index_expense_categories_on_company_id"
  end

  create_table "expenses", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "expense_category_id", null: false
    t.uuid "user_id", null: false
    t.string "description", null: false
    t.integer "amount_cents", null: false
    t.date "expense_date", null: false
    t.string "recurrence", default: "one_time", null: false
    t.string "reference_number"
    t.boolean "is_auto_generated", default: false, null: false
    t.string "source_record_type"
    t.uuid "source_record_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.uuid "treasury_id"
    t.uuid "company_id", null: false
    t.datetime "reversed_at"
    t.string "party_type"
    t.uuid "party_id"
    t.uuid "location_id"
    t.uuid "cash_drawer_session_id"
    t.index ["cash_drawer_session_id"], name: "index_expenses_on_cash_drawer_session_id"
    t.index ["company_id"], name: "index_expenses_on_company_id"
    t.index ["expense_category_id"], name: "index_expenses_on_expense_category_id"
    t.index ["expense_date"], name: "index_expenses_on_expense_date"
    t.index ["is_auto_generated"], name: "index_expenses_on_is_auto_generated"
    t.index ["location_id"], name: "index_expenses_on_location_id"
    t.index ["party_type", "party_id"], name: "index_expenses_on_party"
    t.index ["reversed_at"], name: "index_expenses_on_reversed_at"
    t.index ["source_record_type", "source_record_id"], name: "index_expenses_on_source_record_type_and_source_record_id"
    t.index ["treasury_id"], name: "index_expenses_on_treasury_id"
    t.index ["user_id"], name: "index_expenses_on_user_id"
  end

  create_table "fixed_asset_payments", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "company_id", null: false
    t.uuid "fixed_asset_id", null: false
    t.uuid "user_id", null: false
    t.uuid "treasury_id", null: false
    t.integer "amount_cents", null: false
    t.date "payment_date", null: false
    t.text "notes"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["company_id"], name: "index_fixed_asset_payments_on_company_id"
    t.index ["fixed_asset_id"], name: "index_fixed_asset_payments_on_fixed_asset_id"
    t.index ["payment_date"], name: "index_fixed_asset_payments_on_payment_date"
    t.index ["treasury_id"], name: "index_fixed_asset_payments_on_treasury_id"
    t.index ["user_id"], name: "index_fixed_asset_payments_on_user_id"
  end

  create_table "fixed_assets", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "company_id", null: false
    t.uuid "location_id"
    t.uuid "recorded_by_id", null: false
    t.string "name", null: false
    t.string "asset_type", null: false
    t.date "purchase_date", null: false
    t.integer "purchase_price_cents", default: 0, null: false
    t.integer "current_value_cents", default: 0, null: false
    t.integer "useful_life_years"
    t.string "serial_number"
    t.text "notes"
    t.boolean "active", default: true, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.uuid "paid_from_treasury_id"
    t.boolean "on_credit", default: false, null: false
    t.string "supplier_name"
    t.index ["company_id", "active"], name: "index_fixed_assets_on_company_id_and_active"
    t.index ["company_id", "asset_type"], name: "index_fixed_assets_on_company_id_and_asset_type"
    t.index ["company_id"], name: "index_fixed_assets_on_company_id"
    t.index ["location_id"], name: "index_fixed_assets_on_location_id"
    t.index ["paid_from_treasury_id"], name: "index_fixed_assets_on_paid_from_treasury_id"
    t.index ["recorded_by_id"], name: "index_fixed_assets_on_recorded_by_id"
  end

  create_table "gift_cards", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.string "code", null: false
    t.integer "balance_cents", default: 0, null: false
    t.boolean "active", default: true, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.uuid "company_id", null: false
    t.index ["company_id", "code"], name: "index_gift_cards_on_company_id_and_code", unique: true
    t.index ["company_id"], name: "index_gift_cards_on_company_id"
  end

  create_table "import_shipments", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "company_id", null: false
    t.uuid "user_id", null: false
    t.uuid "location_id"
    t.string "shipment_number", null: false
    t.string "status", default: "open", null: false
    t.date "arrival_date"
    t.datetime "finalized_at"
    t.text "notes"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["company_id", "shipment_number"], name: "index_import_shipments_on_company_id_and_shipment_number", unique: true
    t.index ["company_id"], name: "index_import_shipments_on_company_id"
    t.index ["location_id"], name: "index_import_shipments_on_location_id"
    t.index ["user_id"], name: "index_import_shipments_on_user_id"
  end

  create_table "income_categories", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.string "name", null: false
    t.string "category_type", null: false
    t.boolean "system_managed", default: false, null: false
    t.integer "position", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.uuid "company_id", null: false
    t.integer "account_code", null: false
    t.boolean "requires_location", default: false, null: false
    t.index ["company_id", "account_code"], name: "index_income_categories_on_company_id_and_account_code", unique: true
    t.index ["company_id", "name"], name: "index_income_categories_on_company_id_and_name", unique: true
    t.index ["company_id"], name: "index_income_categories_on_company_id"
  end

  create_table "incomes", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "income_category_id", null: false
    t.uuid "user_id", null: false
    t.string "description", null: false
    t.integer "amount_cents", null: false
    t.date "income_date", null: false
    t.string "recurrence", default: "one_time", null: false
    t.string "reference_number"
    t.boolean "is_auto_generated", default: false, null: false
    t.string "source_record_type"
    t.uuid "source_record_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.uuid "treasury_id"
    t.uuid "company_id", null: false
    t.datetime "reversed_at"
    t.string "party_type"
    t.uuid "party_id"
    t.uuid "location_id"
    t.index ["company_id"], name: "index_incomes_on_company_id"
    t.index ["income_category_id"], name: "index_incomes_on_income_category_id"
    t.index ["income_date"], name: "index_incomes_on_income_date"
    t.index ["is_auto_generated"], name: "index_incomes_on_is_auto_generated"
    t.index ["location_id"], name: "index_incomes_on_location_id"
    t.index ["party_type", "party_id"], name: "index_incomes_on_party"
    t.index ["reversed_at"], name: "index_incomes_on_reversed_at"
    t.index ["source_record_type", "source_record_id"], name: "index_incomes_on_source_record_type_and_source_record_id"
    t.index ["treasury_id"], name: "index_incomes_on_treasury_id"
    t.index ["user_id"], name: "index_incomes_on_user_id"
  end

  create_table "ingredient_categories", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.string "name", null: false
    t.integer "position", default: 0
    t.boolean "active", default: true
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.uuid "company_id", null: false
    t.string "code", null: false
    t.index "company_id, lower((code)::text)", name: "index_ingredient_categories_on_company_and_lower_code", unique: true
    t.index ["company_id", "name"], name: "index_ingredient_categories_on_company_id_and_name", unique: true
    t.index ["company_id"], name: "index_ingredient_categories_on_company_id"
  end

  create_table "ingredient_location_accesses", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "ingredient_id", null: false
    t.uuid "location_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["ingredient_id", "location_id"], name: "index_ingredient_location_accesses_on_ingredient_and_location", unique: true
    t.index ["location_id"], name: "index_ingredient_location_accesses_on_location_id"
  end

  create_table "ingredient_locations", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "ingredient_id", null: false
    t.uuid "location_id", null: false
    t.decimal "quantity_on_hand", precision: 15, scale: 3, default: "0.0", null: false
    t.decimal "reorder_threshold", precision: 15, scale: 3, default: "0.0", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.decimal "max_quantity", precision: 15, scale: 3, default: "0.0", null: false
    t.index ["ingredient_id", "location_id"], name: "index_ingredient_locations_on_ingredient_id_and_location_id", unique: true
    t.index ["ingredient_id"], name: "index_ingredient_locations_on_ingredient_id"
    t.index ["location_id"], name: "index_ingredient_locations_on_location_id"
  end

  create_table "ingredient_option_values", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "ingredient_id", null: false
    t.uuid "product_option_id", null: false
    t.uuid "product_option_value_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["ingredient_id", "product_option_id"], name: "index_ingredient_option_values_one_per_option", unique: true
    t.index ["product_option_id"], name: "index_ingredient_option_values_on_product_option_id"
    t.index ["product_option_value_id"], name: "index_ingredient_option_values_on_product_option_value_id"
  end

  create_table "ingredient_units", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "ingredient_id", null: false
    t.uuid "company_id", null: false
    t.decimal "base_units_per_unit", precision: 14, scale: 4, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.uuid "unit_id", null: false
    t.boolean "purchase_unit", default: false, null: false
    t.index ["company_id"], name: "index_ingredient_units_on_company_id"
    t.index ["ingredient_id"], name: "index_ingredient_units_on_ingredient_id"
    t.index ["ingredient_id"], name: "index_ingredient_units_one_purchase_unit_per_ingredient", unique: true, where: "(purchase_unit = true)"
    t.index ["unit_id"], name: "index_ingredient_units_on_unit_id"
  end

  create_table "ingredients", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "ingredient_category_id", null: false
    t.string "name", null: false
    t.decimal "reorder_threshold", precision: 15, scale: 3, default: "0.0", null: false
    t.decimal "quantity_on_hand", precision: 15, scale: 3, default: "0.0", null: false
    t.decimal "cost_per_unit_cents", precision: 24, scale: 10, default: "0.0", null: false
    t.boolean "active", default: true
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.uuid "company_id", null: false
    t.integer "shelf_life_days"
    t.uuid "unit_id", null: false
    t.string "code", null: false
    t.decimal "max_quantity", precision: 15, scale: 3, default: "0.0", null: false
    t.bigint "selling_price_cents", default: 0, null: false
    t.string "cost_source", default: "manual", null: false
    t.datetime "cost_synced_at"
    t.boolean "all_locations", default: true, null: false
    t.uuid "count_unit_id"
    t.decimal "average_cost_cents", precision: 24, scale: 10
    t.datetime "average_cost_at"
    t.string "item_type", default: "stock", null: false
    t.uuid "expense_category_id"
    t.uuid "product_family_id"
    t.uuid "supply_location_id"
    t.index "company_id, lower((code)::text)", name: "index_ingredients_on_company_and_lower_code", unique: true
    t.index ["active"], name: "index_ingredients_on_active"
    t.index ["company_id", "item_type"], name: "index_ingredients_on_company_id_and_item_type"
    t.index ["company_id", "name"], name: "index_ingredients_on_company_id_and_name", unique: true
    t.index ["company_id"], name: "index_ingredients_on_company_id"
    t.index ["count_unit_id"], name: "index_ingredients_on_count_unit_id"
    t.index ["expense_category_id"], name: "index_ingredients_on_expense_category_id"
    t.index ["ingredient_category_id"], name: "index_ingredients_on_ingredient_category_id"
    t.index ["name"], name: "index_ingredients_on_name"
    t.index ["product_family_id"], name: "index_ingredients_on_product_family_id"
    t.index ["supply_location_id"], name: "index_ingredients_on_supply_location_id"
    t.index ["unit_id"], name: "index_ingredients_on_unit_id"
  end

  create_table "inventory_snapshots", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "company_id", null: false
    t.date "snapshot_date", null: false
    t.integer "value_cents", default: 0, null: false
    t.string "label"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["company_id", "snapshot_date"], name: "index_inventory_snapshots_on_company_and_date", unique: true
    t.index ["company_id"], name: "index_inventory_snapshots_on_company_id"
  end

  create_table "journal_entries", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "company_id", null: false
    t.uuid "created_by_id", null: false
    t.string "entry_number", null: false
    t.date "date", null: false
    t.string "description", null: false
    t.string "source_record_type"
    t.uuid "source_record_id"
    t.string "entry_type", default: "auto", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.uuid "reversal_of_id"
    t.uuid "location_id"
    t.index ["company_id", "date"], name: "index_journal_entries_on_company_id_and_date"
    t.index ["company_id", "entry_number"], name: "index_journal_entries_on_company_id_and_entry_number", unique: true
    t.index ["company_id"], name: "index_journal_entries_on_company_id"
    t.index ["created_by_id"], name: "index_journal_entries_on_created_by_id"
    t.index ["location_id"], name: "index_journal_entries_on_location_id"
    t.index ["reversal_of_id"], name: "index_journal_entries_on_reversal_of_id"
    t.index ["source_record_type", "source_record_id"], name: "idx_on_source_record_type_source_record_id_459d508040"
  end

  create_table "journal_entry_lines", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "journal_entry_id", null: false
    t.uuid "treasury_id"
    t.integer "account_code", null: false
    t.string "account_name", null: false
    t.string "account_type", null: false
    t.integer "debit_cents", default: 0, null: false
    t.integer "credit_cents", default: 0, null: false
    t.string "notes"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["journal_entry_id", "account_code"], name: "index_journal_entry_lines_on_journal_entry_id_and_account_code"
    t.index ["journal_entry_id"], name: "index_journal_entry_lines_on_journal_entry_id"
    t.index ["treasury_id"], name: "index_journal_entry_lines_on_treasury_id"
  end

  create_table "landing_counts", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.string "page", null: false
    t.string "source", null: false
    t.date "counted_on", null: false
    t.integer "visits", default: 0, null: false
    t.integer "whatsapp_clicks", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["counted_on", "page", "source"], name: "index_landing_counts_on_counted_on_and_page_and_source", unique: true
  end

  create_table "lead_activities", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "lead_id", null: false
    t.uuid "user_id"
    t.string "activity_type", null: false
    t.text "note"
    t.datetime "occurred_at", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.date "next_follow_up_on"
    t.datetime "edited_at"
    t.index ["lead_id"], name: "index_lead_activities_on_lead_id"
    t.index ["occurred_at"], name: "index_lead_activities_on_occurred_at"
    t.index ["user_id"], name: "index_lead_activities_on_user_id"
  end

  create_table "leads", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "company_id", null: false
    t.uuid "location_id"
    t.uuid "assigned_user_id", null: false
    t.uuid "created_by_id", null: false
    t.uuid "customer_id"
    t.string "name", null: false
    t.string "phone"
    t.string "phone_secondary"
    t.string "email"
    t.string "source"
    t.string "stage", default: "new", null: false
    t.string "lost_reason"
    t.text "lost_reason_note"
    t.date "next_follow_up_at"
    t.datetime "converted_at"
    t.datetime "lost_at"
    t.text "notes"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.text "address"
    t.index ["assigned_user_id"], name: "index_leads_on_assigned_user_id"
    t.index ["company_id", "stage"], name: "index_leads_on_company_id_and_stage"
    t.index ["company_id"], name: "index_leads_on_company_id"
    t.index ["created_by_id"], name: "index_leads_on_created_by_id"
    t.index ["customer_id"], name: "index_leads_on_customer_id"
    t.index ["location_id"], name: "index_leads_on_location_id"
  end

  create_table "loans", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "company_id", null: false
    t.string "name", null: false
    t.string "loan_type", default: "bank_loan", null: false
    t.integer "account_code", null: false
    t.bigint "principal_cents", default: 0, null: false
    t.decimal "interest_rate", precision: 5, scale: 2, default: "0.0"
    t.date "disbursement_date"
    t.date "due_date"
    t.boolean "active", default: true, null: false
    t.text "notes"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.integer "installments_total"
    t.index ["company_id", "account_code"], name: "index_loans_on_company_id_and_account_code", unique: true
    t.index ["company_id"], name: "index_loans_on_company_id"
  end

  create_table "location_menu_items", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "location_id", null: false
    t.uuid "menu_item_id", null: false
    t.boolean "available", default: false, null: false
    t.integer "price_override_cents"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["location_id", "menu_item_id"], name: "index_location_menu_items_on_location_id_and_menu_item_id", unique: true
    t.index ["location_id"], name: "index_location_menu_items_on_location_id"
    t.index ["menu_item_id"], name: "index_location_menu_items_on_menu_item_id"
  end

  create_table "location_operating_days", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "company_id", null: false
    t.uuid "location_id", null: false
    t.date "business_date", null: false
    t.datetime "opened_at", null: false
    t.uuid "opened_by_id"
    t.datetime "closed_at"
    t.uuid "closed_by_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["closed_by_id"], name: "index_location_operating_days_on_closed_by_id"
    t.index ["company_id", "location_id", "business_date"], name: "idx_on_company_id_location_id_business_date_e26ae21c0d"
    t.index ["company_id"], name: "index_location_operating_days_on_company_id"
    t.index ["location_id"], name: "index_location_operating_days_on_location_id"
    t.index ["location_id"], name: "index_location_operating_days_one_open_per_location", unique: true, where: "(closed_at IS NULL)"
    t.index ["opened_by_id"], name: "index_location_operating_days_on_opened_by_id"
  end

  create_table "locations", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "company_id", null: false
    t.string "name", null: false
    t.string "location_type", default: "branch", null: false
    t.text "address"
    t.string "phone"
    t.boolean "active", default: true, null: false
    t.integer "position", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "slug", null: false
    t.boolean "public_menu_enabled", default: false, null: false
    t.string "whatsapp_number"
    t.integer "business_day_start_hour"
    t.string "business_day_mode", default: "automatic", null: false
    t.uuid "deposit_treasury_id"
    t.boolean "default_production_location", default: false, null: false
    t.boolean "default_sales_location", default: false, null: false
    t.integer "table_count"
    t.boolean "table_service", default: false, null: false
    t.string "edit_orders_pin_digest"
    t.integer "edit_orders_pin_failed_attempts", default: 0, null: false
    t.datetime "edit_orders_pin_locked_until"
    t.uuid "cash_over_treasury_id"
    t.uuid "cash_over_income_category_id"
    t.uuid "cash_short_expense_category_id"
    t.string "void_orders_pin_digest"
    t.integer "void_orders_pin_failed_attempts", default: 0, null: false
    t.datetime "void_orders_pin_locked_until"
    t.string "discount_pin_digest"
    t.integer "discount_pin_failed_attempts", default: 0, null: false
    t.datetime "discount_pin_locked_until"
    t.boolean "online_ordering_enabled", default: false, null: false
    t.time "online_open_time"
    t.time "online_close_time"
    t.integer "online_accept_timeout_minutes", default: 10, null: false
    t.integer "online_max_order_cents"
    t.boolean "pos_top_sellers_enabled", default: false, null: false
    t.boolean "free_table_on_payment", default: true, null: false
    t.boolean "call_center_enabled", default: false, null: false
    t.boolean "online_top_sellers_enabled", default: false, null: false
    t.uuid "top_seller_pinned_item_ids", default: [], null: false, array: true
    t.boolean "require_delivery_area", default: false, null: false
    t.integer "cash_variance_alert_cents", default: 100000, null: false
    t.boolean "add_only_edits_without_pin", default: false, null: false
    t.decimal "food_cost_target_pct", precision: 5, scale: 2, default: "30.0", null: false
    t.boolean "storefront_orders_enabled", default: false, null: false
    t.string "pickup_customer_mode", default: "optional", null: false
    t.string "table_customer_mode", default: "optional", null: false
    t.boolean "receipt_claim_qr", default: false, null: false
    t.integer "online_prep_min_minutes"
    t.integer "online_prep_max_minutes"
    t.boolean "online_tracking_enabled", default: false, null: false
    t.boolean "blind_drawer_close", default: false, null: false
    t.index ["active"], name: "index_locations_on_active"
    t.index ["cash_over_income_category_id"], name: "index_locations_on_cash_over_income_category_id"
    t.index ["cash_over_treasury_id"], name: "index_locations_on_cash_over_treasury_id"
    t.index ["cash_short_expense_category_id"], name: "index_locations_on_cash_short_expense_category_id"
    t.index ["company_id", "name"], name: "index_locations_on_company_id_and_name", unique: true
    t.index ["company_id", "slug"], name: "index_locations_on_company_id_and_slug", unique: true
    t.index ["company_id"], name: "index_locations_on_company_id"
    t.index ["deposit_treasury_id"], name: "index_locations_on_deposit_treasury_id"
  end

  create_table "loyalty_transactions", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "customer_id", null: false
    t.uuid "order_id"
    t.string "transaction_type", null: false
    t.integer "points", null: false
    t.string "description"
    t.datetime "created_at", null: false
    t.index ["customer_id"], name: "index_loyalty_transactions_on_customer_id"
    t.index ["order_id"], name: "index_loyalty_transactions_on_order_id"
  end

  create_table "manufacturing_runs", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "manufacturing_template_id", null: false
    t.uuid "user_id", null: false
    t.decimal "runs_count", precision: 15, scale: 3, null: false
    t.date "occurred_on", null: false
    t.text "notes"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.uuid "location_id"
    t.integer "shelf_life_days", null: false
    t.uuid "company_id", null: false
    t.string "run_number", null: false
    t.decimal "main_input_quantity", precision: 15, scale: 3
    t.uuid "main_input_unit_id"
    t.datetime "reversed_at"
    t.uuid "reversed_by_id"
    t.boolean "automatic", default: false, null: false
    t.index ["company_id", "run_number"], name: "index_manufacturing_runs_on_company_id_and_run_number", unique: true
    t.index ["company_id"], name: "index_manufacturing_runs_on_company_id"
    t.index ["location_id"], name: "index_manufacturing_runs_on_location_id"
    t.index ["main_input_unit_id"], name: "index_manufacturing_runs_on_main_input_unit_id"
    t.index ["manufacturing_template_id"], name: "index_manufacturing_runs_on_manufacturing_template_id"
    t.index ["occurred_on"], name: "index_manufacturing_runs_on_occurred_on"
    t.index ["reversed_at"], name: "index_manufacturing_runs_on_reversed_at"
    t.index ["reversed_by_id"], name: "index_manufacturing_runs_on_reversed_by_id"
    t.index ["user_id"], name: "index_manufacturing_runs_on_user_id"
  end

  create_table "manufacturing_template_lines", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "manufacturing_template_id", null: false
    t.uuid "ingredient_id", null: false
    t.decimal "quantity_used", precision: 15, scale: 3, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.uuid "unit_id"
    t.index ["ingredient_id"], name: "index_manufacturing_template_lines_on_ingredient_id"
    t.index ["manufacturing_template_id", "ingredient_id"], name: "index_mfg_template_lines_on_template_and_ingredient", unique: true
    t.index ["manufacturing_template_id"], name: "idx_on_manufacturing_template_id_0bc4795371"
    t.index ["unit_id"], name: "index_manufacturing_template_lines_on_unit_id"
  end

  create_table "manufacturing_template_locations", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "manufacturing_template_id", null: false
    t.uuid "location_id", null: false
    t.string "mode", default: "manual", null: false
    t.date "automatic_since"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["location_id"], name: "index_manufacturing_template_locations_on_location_id"
    t.index ["manufacturing_template_id", "location_id"], name: "index_mfg_template_locations_on_template_and_location", unique: true
  end

  create_table "manufacturing_templates", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.string "name", null: false
    t.uuid "output_ingredient_id", null: false
    t.decimal "yield_quantity", precision: 15, scale: 3, default: "1.0", null: false
    t.boolean "active", default: true, null: false
    t.integer "position", default: 0, null: false
    t.text "notes"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.uuid "company_id", null: false
    t.uuid "yield_unit_id"
    t.string "control_mode", default: "runs", null: false
    t.uuid "main_ingredient_id"
    t.index ["active"], name: "index_manufacturing_templates_on_active"
    t.index ["company_id", "name"], name: "index_manufacturing_templates_on_company_id_and_name", unique: true
    t.index ["company_id"], name: "index_manufacturing_templates_on_company_id"
    t.index ["main_ingredient_id"], name: "index_manufacturing_templates_on_main_ingredient_id"
    t.index ["output_ingredient_id"], name: "index_manufacturing_templates_on_output_ingredient_id"
    t.index ["yield_unit_id"], name: "index_manufacturing_templates_on_yield_unit_id"
  end

  create_table "menu_item_modifier_groups", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "menu_item_id", null: false
    t.uuid "modifier_group_id", null: false
    t.integer "position"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.boolean "recipe_matrix", default: false, null: false
    t.integer "split_count"
    t.uuid "standard_modifier_id"
    t.index ["menu_item_id", "modifier_group_id"], name: "index_menu_item_modifier_groups_unique", unique: true
    t.index ["menu_item_id"], name: "index_menu_item_modifier_groups_on_menu_item_id"
    t.index ["modifier_group_id"], name: "index_menu_item_modifier_groups_on_modifier_group_id"
    t.index ["standard_modifier_id"], name: "index_menu_item_modifier_groups_on_standard_modifier_id"
    t.check_constraint "split_count IS NULL OR split_count > 0", name: "menu_item_modifier_groups_split_count_positive"
  end

  create_table "menu_items", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "category_id", null: false
    t.string "name", null: false
    t.text "description"
    t.integer "base_price_cents", null: false
    t.string "tax_category", default: "food", null: false
    t.boolean "available", default: true, null: false
    t.integer "position"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.uuid "company_id", null: false
    t.string "code", null: false
    t.string "kitchen_details"
    t.index "company_id, lower((code)::text)", name: "index_menu_items_on_company_and_lower_code", unique: true
    t.index ["available"], name: "index_menu_items_on_available"
    t.index ["category_id"], name: "index_menu_items_on_category_id"
    t.index ["company_id"], name: "index_menu_items_on_company_id"
  end

  create_table "menu_promos", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "company_id", null: false
    t.uuid "menu_item_id", null: false
    t.uuid "location_id"
    t.string "name", null: false
    t.integer "promo_price_cents", null: false
    t.datetime "starts_at", null: false
    t.datetime "ends_at", null: false
    t.boolean "highlight", default: true, null: false
    t.boolean "active", default: true, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.uuid "modifier_id"
    t.index ["company_id", "starts_at", "ends_at"], name: "index_menu_promos_on_company_id_and_starts_at_and_ends_at"
    t.index ["company_id"], name: "index_menu_promos_on_company_id"
    t.index ["location_id"], name: "index_menu_promos_on_location_id"
    t.index ["menu_item_id", "starts_at", "ends_at"], name: "index_menu_promos_on_menu_item_id_and_starts_at_and_ends_at"
    t.index ["menu_item_id"], name: "index_menu_promos_on_menu_item_id"
    t.index ["modifier_id"], name: "index_menu_promos_on_modifier_id"
  end

  create_table "menu_visits", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "company_id", null: false
    t.uuid "location_id", null: false
    t.string "visitor_id", null: false
    t.string "source", default: "direct", null: false
    t.integer "furthest_step", default: 0, null: false
    t.boolean "ordering_open", default: false, null: false
    t.date "business_date", null: false
    t.datetime "started_at", null: false
    t.datetime "last_seen_at", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "fulfillment"
    t.string "last_field"
    t.string "last_refusal"
    t.jsonb "refusals", default: {}, null: false
    t.index ["company_id", "business_date"], name: "index_menu_visits_on_company_id_and_business_date"
    t.index ["company_id", "visitor_id", "started_at"], name: "index_menu_visits_on_company_id_and_visitor_id_and_started_at"
    t.index ["location_id", "visitor_id", "last_seen_at"], name: "idx_on_location_id_visitor_id_last_seen_at_59502a385e"
  end

  create_table "modifier_groups", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.string "name", null: false
    t.boolean "required", default: false, null: false
    t.boolean "multi_select", default: false, null: false
    t.integer "position"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.uuid "company_id", null: false
    t.integer "max_selections"
    t.string "public_name"
    t.boolean "split", default: false, null: false
    t.index ["company_id"], name: "index_modifier_groups_on_company_id"
  end

  create_table "modifier_recipes", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "modifier_id", null: false
    t.uuid "ingredient_id", null: false
    t.decimal "quantity", precision: 16, scale: 4, null: false
    t.uuid "company_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.uuid "unit_id"
    t.index ["company_id"], name: "index_modifier_recipes_on_company_id"
    t.index ["ingredient_id"], name: "index_modifier_recipes_on_ingredient_id"
    t.index ["modifier_id", "ingredient_id"], name: "index_modifier_recipes_on_modifier_id_and_ingredient_id", unique: true
    t.index ["modifier_id"], name: "index_modifier_recipes_on_modifier_id"
    t.index ["unit_id"], name: "index_modifier_recipes_on_unit_id"
  end

  create_table "modifiers", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "modifier_group_id", null: false
    t.string "name", null: false
    t.integer "price_adjustment_cents", default: 0, null: false
    t.integer "position"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.uuid "company_id", null: false
    t.boolean "active", default: true, null: false
    t.index ["company_id"], name: "index_modifiers_on_company_id"
    t.index ["modifier_group_id"], name: "index_modifiers_on_modifier_group_id"
  end

  create_table "notifications", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.string "recipient_type", null: false
    t.uuid "recipient_id", null: false
    t.string "notification_type"
    t.jsonb "params"
    t.datetime "read_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.uuid "company_id", null: false
    t.index ["company_id"], name: "index_notifications_on_company_id"
    t.index ["read_at"], name: "index_notifications_on_read_at"
    t.index ["recipient_type", "recipient_id"], name: "index_notifications_on_recipient"
  end

  create_table "online_order_requests", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "company_id", null: false
    t.uuid "location_id", null: false
    t.uuid "customer_id"
    t.uuid "delivery_area_id"
    t.uuid "order_id"
    t.uuid "decided_by_id"
    t.string "status", default: "pending", null: false
    t.string "token", null: false
    t.string "fulfillment", null: false
    t.string "customer_name", null: false
    t.string "phone", null: false
    t.text "address"
    t.text "note"
    t.jsonb "cart", default: [], null: false
    t.jsonb "quote", default: {}, null: false
    t.integer "total_cents", default: 0, null: false
    t.integer "delivery_fee_cents", default: 0, null: false
    t.string "ip"
    t.string "user_agent"
    t.string "reject_reason"
    t.datetime "decided_at"
    t.datetime "expires_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.jsonb "checks", default: {}, null: false
    t.text "reject_note"
    t.boolean "blocked_phone", default: false, null: false
    t.string "payment_method", default: "cash", null: false
    t.boolean "prepaid", default: false, null: false
    t.string "channel", default: "public", null: false
    t.uuid "created_by_id"
    t.jsonb "upsell", default: {}, null: false
    t.uuid "menu_visit_id"
    t.boolean "verified_phone", default: false, null: false
    t.integer "eta_min_minutes"
    t.integer "eta_max_minutes"
    t.datetime "opened_at"
    t.integer "delivery_fee_discount_cents", default: 0, null: false
    t.string "submission_key"
    t.index ["company_id", "created_by_id", "created_at"], name: "idx_on_company_id_created_by_id_created_at_f5142bc2c2"
    t.index ["company_id", "ip", "created_at"], name: "idx_on_company_id_ip_created_at_5cc7233531"
    t.index ["company_id", "phone", "created_at"], name: "idx_on_company_id_phone_created_at_09f9c425ff"
    t.index ["company_id"], name: "index_online_order_requests_on_company_id"
    t.index ["customer_id"], name: "index_online_order_requests_on_customer_id"
    t.index ["decided_by_id"], name: "index_online_order_requests_on_decided_by_id"
    t.index ["delivery_area_id"], name: "index_online_order_requests_on_delivery_area_id"
    t.index ["location_id", "status", "created_at"], name: "idx_on_location_id_status_created_at_ce190dd1e3"
    t.index ["location_id", "submission_key"], name: "index_online_order_requests_on_location_id_and_submission_key", where: "(submission_key IS NOT NULL)"
    t.index ["location_id"], name: "index_online_order_requests_on_location_id"
    t.index ["menu_visit_id"], name: "index_online_order_requests_on_menu_visit_id"
    t.index ["order_id"], name: "index_online_order_requests_on_order_id", unique: true
    t.index ["token"], name: "index_online_order_requests_on_token", unique: true
  end

  create_table "online_payment_methods", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "company_id", null: false
    t.uuid "location_id", null: false
    t.string "payment_method", null: false
    t.boolean "enabled", default: false, null: false
    t.boolean "requires_proof", default: false, null: false
    t.text "pay_to"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["company_id"], name: "index_online_payment_methods_on_company_id"
    t.index ["location_id", "payment_method"], name: "index_online_payment_methods_on_location_id_and_payment_method", unique: true
    t.index ["location_id"], name: "index_online_payment_methods_on_location_id"
  end

  create_table "option_presets", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "company_id", null: false
    t.string "name", null: false
    t.text "values", default: [], null: false, array: true
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index "company_id, lower((name)::text)", name: "index_option_presets_on_company_and_lower_name", unique: true
    t.index ["company_id"], name: "index_option_presets_on_company_id"
  end

  create_table "order_discounts", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "order_id", null: false
    t.uuid "discount_rule_id"
    t.string "description", null: false
    t.integer "amount_cents", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.uuid "menu_promo_id"
    t.uuid "order_item_id"
    t.string "discount_type"
    t.decimal "percent", precision: 5, scale: 2
    t.integer "requested_amount_cents"
    t.text "reason"
    t.uuid "applied_by_id"
    t.boolean "pin_approved", default: false, null: false
    t.integer "rounding_cents", default: 0, null: false
    t.uuid "cheapest_free_offer_id"
    t.index ["applied_by_id"], name: "index_order_discounts_on_applied_by_id"
    t.index ["cheapest_free_offer_id"], name: "index_order_discounts_on_cheapest_free_offer_id"
    t.index ["discount_rule_id"], name: "index_order_discounts_on_discount_rule_id"
    t.index ["menu_promo_id"], name: "index_order_discounts_on_menu_promo_id"
    t.index ["order_id"], name: "index_order_discounts_on_order_id"
    t.index ["order_item_id"], name: "index_order_discounts_on_order_item_id"
  end

  create_table "order_events", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "order_id", null: false
    t.string "event_type", null: false
    t.uuid "user_id"
    t.text "description"
    t.datetime "created_at", null: false
    t.index ["order_id"], name: "index_order_events_on_order_id"
    t.index ["user_id"], name: "index_order_events_on_user_id"
  end

  create_table "order_item_modifiers", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "order_item_id", null: false
    t.uuid "modifier_id", null: false
    t.string "name", null: false
    t.integer "price_adjustment_cents", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.integer "quantity", default: 1, null: false
    t.index ["modifier_id"], name: "index_order_item_modifiers_on_modifier_id"
    t.index ["order_item_id"], name: "index_order_item_modifiers_on_order_item_id"
    t.check_constraint "quantity > 0", name: "order_item_modifiers_quantity_positive"
  end

  create_table "order_items", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "order_id", null: false
    t.uuid "menu_item_id"
    t.uuid "combo_id"
    t.integer "quantity", default: 1, null: false
    t.integer "unit_price_cents", null: false
    t.text "notes"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["combo_id"], name: "index_order_items_on_combo_id"
    t.index ["menu_item_id"], name: "index_order_items_on_menu_item_id"
    t.index ["order_id"], name: "index_order_items_on_order_id"
  end

  create_table "orders", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "customer_id"
    t.uuid "user_id", null: false
    t.string "order_number"
    t.string "status", default: "draft", null: false
    t.integer "subtotal_cents"
    t.integer "discount_cents", default: 0, null: false
    t.integer "tax_cents"
    t.integer "tip_cents", default: 0, null: false
    t.integer "total_cents"
    t.text "notes"
    t.string "receipt_sent_via"
    t.string "receipt_token"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "order_type", default: "pickup", null: false
    t.string "table_number"
    t.text "delivery_address"
    t.uuid "company_id", null: false
    t.uuid "location_id"
    t.uuid "staff_meal_user_id"
    t.uuid "workstation_id"
    t.date "business_date"
    t.string "client_uuid"
    t.string "offline_number"
    t.datetime "kitchen_sent_at"
    t.integer "delivery_fee_cents", default: 0, null: false
    t.uuid "delivery_fee_drawer_session_id"
    t.datetime "unlocked_for_edit_at"
    t.uuid "unlocked_for_edit_by_id"
    t.integer "edit_count", default: 0, null: false
    t.datetime "placed_at"
    t.string "source", default: "pos", null: false
    t.uuid "delivery_area_id"
    t.string "customer_skip_reason"
    t.jsonb "edit_baseline"
    t.datetime "customer_claimed_at"
    t.datetime "upsell_offered_at"
    t.datetime "prep_started_at"
    t.uuid "prep_started_by_id"
    t.datetime "ready_at"
    t.uuid "ready_by_id"
    t.datetime "picked_up_at"
    t.uuid "picked_up_by_id"
    t.datetime "delivered_at"
    t.uuid "delivered_by_id"
    t.datetime "completed_at"
    t.uuid "completed_by_id"
    t.integer "delivery_fee_discount_cents", default: 0, null: false
    t.index "company_id, COALESCE(location_id, '00000000-0000-0000-0000-000000000000'::uuid), business_date, order_number", name: "index_orders_on_branch_day_order_number", unique: true, where: "(business_date IS NOT NULL)"
    t.index ["company_id", "business_date"], name: "index_orders_on_company_id_and_business_date"
    t.index ["company_id", "client_uuid"], name: "index_orders_on_company_id_and_client_uuid", unique: true, where: "(client_uuid IS NOT NULL)"
    t.index ["company_id", "order_number"], name: "index_orders_on_company_id_and_order_number", unique: true, where: "(business_date IS NULL)"
    t.index ["company_id"], name: "index_orders_on_company_id"
    t.index ["created_at"], name: "index_orders_on_created_at"
    t.index ["customer_id"], name: "index_orders_on_customer_id"
    t.index ["delivery_area_id"], name: "index_orders_on_delivery_area_id"
    t.index ["delivery_fee_drawer_session_id"], name: "index_orders_on_delivery_fee_drawer_session_id"
    t.index ["location_id", "placed_at"], name: "index_orders_on_location_id_and_placed_at"
    t.index ["location_id"], name: "index_orders_on_location_id"
    t.index ["order_type"], name: "index_orders_on_order_type"
    t.index ["receipt_token"], name: "index_orders_on_receipt_token", unique: true
    t.index ["staff_meal_user_id"], name: "index_orders_on_staff_meal_user_id"
    t.index ["status"], name: "index_orders_on_status"
    t.index ["unlocked_for_edit_by_id"], name: "index_orders_on_unlocked_for_edit_by_id"
    t.index ["user_id"], name: "index_orders_on_user_id"
    t.index ["workstation_id"], name: "index_orders_on_workstation_id"
  end

  create_table "overtime_rules", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.string "name", null: false
    t.decimal "daily_threshold_hours", precision: 4, scale: 2
    t.decimal "weekly_threshold_hours", precision: 4, scale: 2, default: "40.0"
    t.decimal "ot_multiplier", precision: 3, scale: 2, default: "1.5"
    t.boolean "active", default: true, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.uuid "company_id", null: false
    t.index ["company_id"], name: "index_overtime_rules_on_company_id"
  end

  create_table "partners", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "company_id", null: false
    t.string "name", null: false
    t.integer "account_code", null: false
    t.decimal "ownership_percentage", precision: 5, scale: 2, null: false
    t.boolean "active", default: true, null: false
    t.text "notes"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["company_id", "account_code"], name: "index_partners_on_company_id_and_account_code", unique: true
    t.index ["company_id"], name: "index_partners_on_company_id"
  end

  create_table "payment_allocations", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "company_id", null: false
    t.string "payment_type", null: false
    t.uuid "payment_id", null: false
    t.string "settles_type", null: false
    t.uuid "settles_id", null: false
    t.bigint "amount_cents", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["company_id"], name: "index_payment_allocations_on_company_id"
    t.index ["payment_type", "payment_id", "settles_type", "settles_id"], name: "index_payment_allocations_unique_pair", unique: true
    t.index ["payment_type", "payment_id"], name: "index_payment_allocations_on_payment"
    t.index ["settles_type", "settles_id"], name: "index_payment_allocations_on_settles"
  end

  create_table "payment_gateway_accounts", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "company_id", null: false
    t.uuid "sales_payment_method_id"
    t.string "provider", default: "paymob", null: false
    t.string "mode", default: "test", null: false
    t.boolean "enabled", default: false, null: false
    t.text "secret_key"
    t.text "public_key"
    t.text "api_key"
    t.text "hmac_secret"
    t.string "card_integration_id"
    t.datetime "last_checked_at"
    t.string "last_check_error"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["company_id", "provider"], name: "index_payment_gateway_accounts_on_company_id_and_provider", unique: true
    t.index ["company_id"], name: "index_payment_gateway_accounts_on_company_id"
    t.index ["sales_payment_method_id"], name: "index_payment_gateway_accounts_on_sales_payment_method_id"
  end

  create_table "payment_method_treasuries", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "company_id", null: false
    t.string "payment_method", null: false
    t.uuid "treasury_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["company_id", "payment_method"], name: "idx_on_company_id_payment_method_91108e522b", unique: true
    t.index ["company_id"], name: "index_payment_method_treasuries_on_company_id"
    t.index ["treasury_id"], name: "index_payment_method_treasuries_on_treasury_id"
  end

  create_table "payments", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "order_id", null: false
    t.string "payment_method", null: false
    t.integer "amount_cents", null: false
    t.integer "tip_cents", default: 0, null: false
    t.string "status", default: "pending", null: false
    t.string "stripe_payment_intent_id"
    t.string "stripe_charge_id"
    t.integer "refunded_amount_cents", default: 0, null: false
    t.string "refund_reason"
    t.uuid "processed_by_user_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.uuid "company_id", null: false
    t.uuid "cash_drawer_session_id"
    t.index ["cash_drawer_session_id"], name: "index_payments_on_cash_drawer_session_id"
    t.index ["company_id"], name: "index_payments_on_company_id"
    t.index ["order_id"], name: "index_payments_on_order_id"
    t.index ["processed_by_user_id"], name: "index_payments_on_processed_by_user_id"
    t.index ["status"], name: "index_payments_on_status"
  end

  create_table "payroll_adjustments", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "user_id", null: false
    t.uuid "recorded_by_id", null: false
    t.string "kind", null: false
    t.string "unit_type", null: false
    t.integer "amount_cents", null: false
    t.date "payroll_month", null: false
    t.text "notes"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.decimal "overtime_hours", precision: 8, scale: 2
    t.date "happened_at", null: false
    t.uuid "company_id", null: false
    t.index ["company_id"], name: "index_payroll_adjustments_on_company_id"
    t.index ["payroll_month"], name: "index_payroll_adjustments_on_payroll_month"
    t.index ["recorded_by_id"], name: "index_payroll_adjustments_on_recorded_by_id"
    t.index ["user_id", "payroll_month"], name: "index_payroll_adjustments_on_user_id_and_payroll_month"
    t.index ["user_id"], name: "index_payroll_adjustments_on_user_id"
  end

  create_table "payroll_advances", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "company_id", null: false
    t.uuid "user_id", null: false
    t.uuid "treasury_id", null: false
    t.uuid "paid_by_id", null: false
    t.date "payroll_month", null: false
    t.date "paid_on", null: false
    t.integer "amount_cents", null: false
    t.text "notes"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.uuid "converted_voucher_id"
    t.index ["company_id"], name: "index_payroll_advances_on_company_id"
    t.index ["converted_voucher_id"], name: "index_payroll_advances_on_converted_voucher_id"
    t.index ["paid_by_id"], name: "index_payroll_advances_on_paid_by_id"
    t.index ["payroll_month"], name: "index_payroll_advances_on_payroll_month"
    t.index ["treasury_id"], name: "index_payroll_advances_on_treasury_id"
    t.index ["user_id"], name: "index_payroll_advances_on_user_id"
  end

  create_table "payroll_snapshots", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "company_id", null: false
    t.uuid "user_id", null: false
    t.uuid "finalized_by_id", null: false
    t.date "payroll_month", null: false
    t.integer "base_salary_cents", default: 0, null: false
    t.integer "daily_rate_cents", default: 0, null: false
    t.integer "penalties_cents", default: 0, null: false
    t.integer "bonuses_cents", default: 0, null: false
    t.integer "net_pay_cents", default: 0, null: false
    t.datetime "finalized_at", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.integer "advances_cents", default: 0, null: false
    t.integer "remaining_pay_cents", default: 0, null: false
    t.uuid "treasury_id"
    t.date "paid_on"
    t.integer "staff_meals_cents", default: 0, null: false
    t.integer "attendance_pay_cents", default: 0, null: false
    t.decimal "payable_days", precision: 6, scale: 2, default: "0.0", null: false
    t.decimal "bonus_days", precision: 6, scale: 2, default: "0.0", null: false
    t.decimal "penalty_days", precision: 6, scale: 2, default: "0.0", null: false
    t.uuid "payout_voucher_id"
    t.integer "deduction_cents", default: 0, null: false
    t.integer "penalties_waived_cents", default: 0, null: false
    t.index ["company_id", "payroll_month"], name: "index_payroll_snapshots_on_company_id_and_payroll_month"
    t.index ["company_id"], name: "index_payroll_snapshots_on_company_id"
    t.index ["finalized_by_id"], name: "index_payroll_snapshots_on_finalized_by_id"
    t.index ["payout_voucher_id"], name: "index_payroll_snapshots_on_payout_voucher_id"
    t.index ["treasury_id"], name: "index_payroll_snapshots_on_treasury_id"
    t.index ["user_id", "payroll_month"], name: "index_payroll_snapshots_on_user_id_and_payroll_month", unique: true
    t.index ["user_id"], name: "index_payroll_snapshots_on_user_id"
  end

  create_table "price_tiers", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "company_id", null: false
    t.string "name", null: false
    t.decimal "discount_percent", precision: 5, scale: 2, default: "0.0", null: false
    t.boolean "active", default: true, null: false
    t.integer "position", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["company_id", "name"], name: "index_price_tiers_on_company_id_and_name", unique: true
    t.index ["company_id"], name: "index_price_tiers_on_company_id"
  end

  create_table "print_logs", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "order_id"
    t.uuid "printer_id"
    t.string "print_type", default: "receipt", null: false
    t.string "status", null: false
    t.text "error_message"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.datetime "claimed_at"
    t.string "claimed_by"
    t.uuid "cash_drawer_session_id"
    t.uuid "workstation_id"
    t.index ["cash_drawer_session_id"], name: "index_print_logs_on_cash_drawer_session_id"
    t.index ["order_id"], name: "index_print_logs_on_order_id"
    t.index ["print_type"], name: "index_print_logs_on_print_type"
    t.index ["printer_id"], name: "index_print_logs_on_printer_id"
    t.index ["status"], name: "index_print_logs_on_status"
    t.index ["workstation_id"], name: "index_print_logs_on_workstation_id"
  end

  create_table "printer_menu_items", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "printer_id", null: false
    t.uuid "menu_item_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["menu_item_id"], name: "index_printer_menu_items_on_menu_item_id"
    t.index ["printer_id", "menu_item_id"], name: "index_printer_menu_items_on_printer_id_and_menu_item_id", unique: true
    t.index ["printer_id"], name: "index_printer_menu_items_on_printer_id"
  end

  create_table "printers", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.string "name", null: false
    t.string "printer_type", default: "receipt", null: false
    t.string "connection_type", default: "network", null: false
    t.string "host"
    t.integer "port", default: 9100
    t.string "station"
    t.string "paper_width", default: "80mm"
    t.boolean "active", default: true, null: false
    t.boolean "is_default", default: false, null: false
    t.text "notes"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.uuid "company_id", null: false
    t.uuid "location_id"
    t.index ["active"], name: "index_printers_on_active"
    t.index ["company_id"], name: "index_printers_on_company_id"
    t.index ["location_id"], name: "index_printers_on_location_id"
    t.index ["name"], name: "index_printers_on_name"
    t.index ["printer_type", "is_default"], name: "index_printers_on_printer_type_and_is_default"
  end

  create_table "product_families", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "company_id", null: false
    t.string "name", null: false
    t.uuid "ingredient_category_id"
    t.boolean "active", default: true, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index "company_id, lower((name)::text)", name: "index_product_families_on_company_and_lower_name", unique: true
    t.index ["company_id"], name: "index_product_families_on_company_id"
    t.index ["ingredient_category_id"], name: "index_product_families_on_ingredient_category_id"
  end

  create_table "product_option_values", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "product_option_id", null: false
    t.string "name", null: false
    t.integer "position", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index "product_option_id, lower((name)::text)", name: "index_product_option_values_on_option_and_lower_name", unique: true
    t.index ["product_option_id"], name: "index_product_option_values_on_product_option_id"
  end

  create_table "product_options", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "product_family_id", null: false
    t.string "name", null: false
    t.integer "position", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index "product_family_id, lower((name)::text)", name: "index_product_options_on_family_and_lower_name", unique: true
    t.index ["product_family_id"], name: "index_product_options_on_product_family_id"
  end

  create_table "push_subscriptions", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "company_id", null: false
    t.uuid "user_id", null: false
    t.text "endpoint", null: false
    t.string "p256dh_key", null: false
    t.string "auth_key", null: false
    t.string "locale"
    t.string "user_agent"
    t.datetime "last_used_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["company_id"], name: "index_push_subscriptions_on_company_id"
    t.index ["endpoint"], name: "index_push_subscriptions_on_endpoint", unique: true
    t.index ["user_id"], name: "index_push_subscriptions_on_user_id"
  end

  create_table "receipt_logs", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "order_id", null: false
    t.string "delivery_method", null: false
    t.string "recipient", null: false
    t.string "status", null: false
    t.datetime "sent_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["order_id"], name: "index_receipt_logs_on_order_id"
  end

  create_table "recipes", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "menu_item_id", null: false
    t.uuid "ingredient_id", null: false
    t.decimal "quantity_used", precision: 16, scale: 4, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.uuid "unit_id"
    t.index ["ingredient_id"], name: "index_recipes_on_ingredient_id"
    t.index ["menu_item_id", "ingredient_id"], name: "index_recipes_on_menu_item_id_and_ingredient_id", unique: true
    t.index ["menu_item_id"], name: "index_recipes_on_menu_item_id"
    t.index ["unit_id"], name: "index_recipes_on_unit_id"
  end

  create_table "roles", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "company_id", null: false
    t.string "key"
    t.string "name", null: false
    t.jsonb "permissions", default: [], null: false
    t.boolean "built_in", default: false, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["company_id", "key"], name: "index_roles_on_company_id_and_key", unique: true, where: "(key IS NOT NULL)"
    t.index ["company_id"], name: "index_roles_on_company_id"
  end

  create_table "sales_payment_method_approvers", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "company_id", null: false
    t.uuid "sales_payment_method_id", null: false
    t.uuid "user_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["company_id"], name: "index_sales_payment_method_approvers_on_company_id"
    t.index ["sales_payment_method_id", "user_id"], name: "index_sales_pm_approvers_on_method_and_user", unique: true
    t.index ["sales_payment_method_id"], name: "index_sales_pm_approvers_on_payment_method_id"
    t.index ["user_id"], name: "index_sales_payment_method_approvers_on_user_id"
  end

  create_table "sales_payment_methods", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "company_id", null: false
    t.string "name", null: false
    t.uuid "treasury_id", null: false
    t.boolean "active", default: true, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.boolean "requires_approval", default: true, null: false
    t.boolean "requires_proof_image", default: false, null: false
    t.string "instructions", limit: 500
    t.boolean "storefront_enabled", default: false, null: false
    t.string "gateway"
    t.index ["company_id", "name"], name: "index_sales_payment_methods_on_company_id_and_name", unique: true
    t.index ["company_id"], name: "index_sales_payment_methods_on_company_id"
    t.index ["treasury_id"], name: "index_sales_payment_methods_on_treasury_id"
  end

  create_table "sales_stage_accesses", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "company_id", null: false
    t.uuid "role_id", null: false
    t.string "stage", null: false
    t.boolean "can_see", default: true, null: false
    t.boolean "notify", default: false, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["company_id"], name: "index_sales_stage_accesses_on_company_id"
    t.index ["role_id", "stage"], name: "index_sales_stage_accesses_on_role_id_and_stage", unique: true
    t.index ["role_id"], name: "index_sales_stage_accesses_on_role_id"
  end

  create_table "shift_logs", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "user_id", null: false
    t.datetime "clocked_in_at", null: false
    t.datetime "clocked_out_at"
    t.integer "break_minutes", default: 0, null: false
    t.integer "hourly_rate_cents", null: false
    t.integer "tips_cents", default: 0, null: false
    t.string "status", default: "active", null: false
    t.text "notes"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.uuid "company_id", null: false
    t.index ["clocked_in_at"], name: "index_shift_logs_on_clocked_in_at"
    t.index ["company_id"], name: "index_shift_logs_on_company_id"
    t.index ["status"], name: "index_shift_logs_on_status"
    t.index ["user_id"], name: "index_shift_logs_on_user_id"
  end

  create_table "shipment_costs", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "import_shipment_id", null: false
    t.uuid "user_id", null: false
    t.uuid "treasury_id"
    t.uuid "expense_id"
    t.string "cost_type", null: false
    t.bigint "amount_cents", null: false
    t.date "incurred_on", null: false
    t.text "description"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["expense_id"], name: "index_shipment_costs_on_expense_id"
    t.index ["import_shipment_id"], name: "index_shipment_costs_on_import_shipment_id"
    t.index ["treasury_id"], name: "index_shipment_costs_on_treasury_id"
    t.index ["user_id"], name: "index_shipment_costs_on_user_id"
  end

  create_table "shipping_companies", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "company_id", null: false
    t.string "name", null: false
    t.uuid "treasury_id"
    t.string "phone"
    t.text "notes"
    t.boolean "active", default: true, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["company_id", "name"], name: "index_shipping_companies_on_company_id_and_name", unique: true
    t.index ["company_id"], name: "index_shipping_companies_on_company_id"
    t.index ["treasury_id"], name: "index_shipping_companies_on_treasury_id"
  end

  create_table "staff_attendances", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "company_id", null: false
    t.uuid "user_id", null: false
    t.uuid "attendance_status_id"
    t.uuid "recorded_by_id"
    t.date "date", null: false
    t.text "notes"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["attendance_status_id"], name: "index_staff_attendances_on_attendance_status_id"
    t.index ["company_id", "date"], name: "index_staff_attendances_on_company_id_and_date"
    t.index ["company_id"], name: "index_staff_attendances_on_company_id"
    t.index ["recorded_by_id"], name: "index_staff_attendances_on_recorded_by_id"
    t.index ["user_id", "date"], name: "index_staff_attendances_on_user_id_and_date", unique: true
    t.index ["user_id"], name: "index_staff_attendances_on_user_id"
  end

  create_table "staff_retirements", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "company_id", null: false
    t.uuid "user_id", null: false
    t.uuid "successor_id", null: false
    t.uuid "retired_by_id", null: false
    t.date "retired_on", null: false
    t.text "note"
    t.jsonb "handed_over", default: {}, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["company_id"], name: "index_staff_retirements_on_company_id"
    t.index ["retired_by_id"], name: "index_staff_retirements_on_retired_by_id"
    t.index ["successor_id"], name: "index_staff_retirements_on_successor_id"
    t.index ["user_id"], name: "index_staff_retirements_on_user_id"
  end

  create_table "stock_adjustments", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "ingredient_id", null: false
    t.uuid "user_id", null: false
    t.uuid "stock_batch_id"
    t.decimal "quantity_delta", precision: 15, scale: 3, null: false
    t.string "adjustment_type", null: false
    t.string "reason_notes"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.uuid "location_id"
    t.uuid "stock_transfer_id"
    t.uuid "unit_id"
    t.decimal "balance_after", precision: 15, scale: 3
    t.decimal "unit_cost_cents", precision: 24, scale: 10
    t.boolean "unit_cost_estimated", default: false, null: false
    t.uuid "vendor_credit_note_id"
    t.string "source_type"
    t.uuid "source_id"
    t.index ["adjustment_type"], name: "index_stock_adjustments_on_adjustment_type"
    t.index ["created_at"], name: "index_stock_adjustments_on_created_at"
    t.index ["ingredient_id"], name: "index_stock_adjustments_on_ingredient_id"
    t.index ["location_id"], name: "index_stock_adjustments_on_location_id"
    t.index ["source_type", "source_id"], name: "index_stock_adjustments_on_source_type_and_source_id"
    t.index ["stock_batch_id"], name: "index_stock_adjustments_on_stock_batch_id"
    t.index ["stock_transfer_id"], name: "index_stock_adjustments_on_stock_transfer_id"
    t.index ["unit_id"], name: "index_stock_adjustments_on_unit_id"
    t.index ["user_id"], name: "index_stock_adjustments_on_user_id"
    t.index ["vendor_credit_note_id"], name: "index_stock_adjustments_on_vendor_credit_note_id"
  end

  create_table "stock_batches", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "ingredient_id", null: false
    t.uuid "supplier_id"
    t.decimal "quantity_received", precision: 15, scale: 3, null: false
    t.decimal "quantity_remaining", precision: 15, scale: 3, null: false
    t.decimal "cost_per_unit_cents", precision: 24, scale: 10, default: "0.0", null: false
    t.date "received_on", null: false
    t.date "expires_on"
    t.string "batch_reference"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.uuid "vendor_invoice_line_id"
    t.uuid "location_id"
    t.decimal "provisional_cost_per_unit_cents", precision: 24, scale: 10
    t.decimal "deficit_covered", precision: 15, scale: 3, default: "0.0", null: false
    t.index ["expires_on"], name: "index_stock_batches_on_expires_on"
    t.index ["ingredient_id"], name: "index_stock_batches_on_ingredient_id"
    t.index ["location_id"], name: "index_stock_batches_on_location_id"
    t.index ["received_on"], name: "index_stock_batches_on_received_on"
    t.index ["supplier_id"], name: "index_stock_batches_on_supplier_id"
    t.index ["vendor_invoice_line_id"], name: "index_stock_batches_on_vendor_invoice_line_id"
  end

  create_table "stock_take_items", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "stock_take_id", null: false
    t.uuid "ingredient_id", null: false
    t.decimal "expected_quantity", precision: 15, scale: 3
    t.decimal "counted_quantity", precision: 15, scale: 3
    t.decimal "variance", precision: 15, scale: 3
    t.boolean "adjusted", default: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.uuid "counted_unit_id"
    t.string "reason"
    t.string "note"
    t.index ["counted_unit_id"], name: "index_stock_take_items_on_counted_unit_id"
    t.index ["ingredient_id"], name: "index_stock_take_items_on_ingredient_id"
    t.index ["stock_take_id"], name: "index_stock_take_items_on_stock_take_id"
  end

  create_table "stock_takes", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "user_id", null: false
    t.string "status", default: "in_progress", null: false
    t.datetime "started_at"
    t.datetime "completed_at"
    t.text "notes"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.uuid "company_id", null: false
    t.uuid "location_id"
    t.uuid "supplier_id"
    t.boolean "items_hand_picked", default: false, null: false
    t.boolean "with_stock_only", default: false, null: false
    t.date "business_date"
    t.index ["company_id"], name: "index_stock_takes_on_company_id"
    t.index ["location_id"], name: "index_stock_takes_on_location_id"
    t.index ["supplier_id"], name: "index_stock_takes_on_supplier_id"
    t.index ["user_id"], name: "index_stock_takes_on_user_id"
  end

  create_table "stock_transfer_lines", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "stock_transfer_id", null: false
    t.uuid "ingredient_id", null: false
    t.decimal "quantity_requested", precision: 15, scale: 3, default: "0.0", null: false
    t.decimal "quantity_sent", precision: 15, scale: 3, default: "0.0"
    t.decimal "quantity_received", precision: 15, scale: 3, default: "0.0"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.uuid "unit_id"
    t.integer "position", default: 0, null: false
    t.decimal "order_limit", precision: 10, scale: 3
    t.decimal "counted_quantity", precision: 15, scale: 3
    t.uuid "source_location_id"
    t.index ["ingredient_id"], name: "index_stock_transfer_lines_on_ingredient_id"
    t.index ["source_location_id"], name: "index_stock_transfer_lines_on_source_location_id"
    t.index ["stock_transfer_id", "ingredient_id"], name: "idx_on_stock_transfer_id_ingredient_id_597e5cba74", unique: true
    t.index ["stock_transfer_id"], name: "index_stock_transfer_lines_on_stock_transfer_id"
    t.index ["unit_id"], name: "index_stock_transfer_lines_on_unit_id"
  end

  create_table "stock_transfer_shipment_lines", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "stock_transfer_shipment_id", null: false
    t.uuid "stock_transfer_line_id", null: false
    t.decimal "quantity_sent", precision: 15, scale: 3, default: "0.0", null: false
    t.decimal "quantity_received", precision: 15, scale: 3
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["stock_transfer_line_id"], name: "index_stock_transfer_shipment_lines_on_stock_transfer_line_id"
    t.index ["stock_transfer_shipment_id", "stock_transfer_line_id"], name: "index_shipment_lines_on_shipment_and_transfer_line", unique: true
    t.index ["stock_transfer_shipment_id"], name: "idx_on_stock_transfer_shipment_id_5df1410351"
  end

  create_table "stock_transfer_shipments", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "stock_transfer_id", null: false
    t.integer "sequence", default: 1, null: false
    t.string "status", default: "in_transit", null: false
    t.uuid "sent_by_id", null: false
    t.uuid "received_by_id"
    t.datetime "sent_at", null: false
    t.datetime "received_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.uuid "voided_by_id"
    t.datetime "voided_at"
    t.text "receipt_notes"
    t.datetime "reverted_at"
    t.text "reverted_reason"
    t.uuid "reverted_by_id"
    t.string "send_token"
    t.index ["received_by_id"], name: "index_stock_transfer_shipments_on_received_by_id"
    t.index ["reverted_by_id"], name: "index_stock_transfer_shipments_on_reverted_by_id"
    t.index ["send_token"], name: "index_stock_transfer_shipments_on_send_token", unique: true
    t.index ["sent_by_id"], name: "index_stock_transfer_shipments_on_sent_by_id"
    t.index ["stock_transfer_id", "sequence"], name: "idx_on_stock_transfer_id_sequence_1bc36b196f", unique: true
    t.index ["stock_transfer_id"], name: "index_stock_transfer_shipments_on_stock_transfer_id"
    t.index ["voided_by_id"], name: "index_stock_transfer_shipments_on_voided_by_id"
  end

  create_table "stock_transfer_template_lines", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "stock_transfer_template_id", null: false
    t.uuid "ingredient_id", null: false
    t.decimal "default_quantity", precision: 15, scale: 3, default: "0.0", null: false
    t.uuid "unit_id"
    t.integer "position", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["ingredient_id"], name: "index_stock_transfer_template_lines_on_ingredient_id"
    t.index ["stock_transfer_template_id", "ingredient_id"], name: "index_st_template_lines_on_template_and_ingredient"
    t.index ["stock_transfer_template_id"], name: "index_st_template_lines_on_template_id"
    t.index ["unit_id"], name: "index_stock_transfer_template_lines_on_unit_id"
  end

  create_table "stock_transfer_templates", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "company_id", null: false
    t.string "name", null: false
    t.boolean "active", default: true, null: false
    t.integer "position", default: 0, null: false
    t.text "notes"
    t.uuid "default_from_location_id"
    t.uuid "default_to_location_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["company_id", "active"], name: "index_stock_transfer_templates_on_company_id_and_active"
    t.index ["company_id", "name"], name: "index_stock_transfer_templates_on_company_id_and_name", unique: true
    t.index ["company_id"], name: "index_stock_transfer_templates_on_company_id"
    t.index ["default_from_location_id"], name: "index_stock_transfer_templates_on_default_from_location_id"
    t.index ["default_to_location_id"], name: "index_stock_transfer_templates_on_default_to_location_id"
  end

  create_table "stock_transfers", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "company_id", null: false
    t.uuid "from_location_id", null: false
    t.uuid "to_location_id", null: false
    t.uuid "requested_by_id", null: false
    t.uuid "sent_by_id"
    t.uuid "received_by_id"
    t.string "transfer_number", null: false
    t.string "status", default: "requested", null: false
    t.text "notes"
    t.datetime "requested_at", null: false
    t.datetime "sent_at"
    t.datetime "received_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.date "transferred_on", null: false
    t.uuid "stock_transfer_template_id"
    t.datetime "closed_short_at"
    t.text "closed_short_reason"
    t.uuid "closed_short_by_id"
    t.index ["closed_short_by_id"], name: "index_stock_transfers_on_closed_short_by_id"
    t.index ["company_id", "transfer_number"], name: "index_stock_transfers_on_company_id_and_transfer_number", unique: true
    t.index ["company_id"], name: "index_stock_transfers_on_company_id"
    t.index ["from_location_id"], name: "index_stock_transfers_on_from_location_id"
    t.index ["received_by_id"], name: "index_stock_transfers_on_received_by_id"
    t.index ["requested_by_id"], name: "index_stock_transfers_on_requested_by_id"
    t.index ["sent_by_id"], name: "index_stock_transfers_on_sent_by_id"
    t.index ["status"], name: "index_stock_transfers_on_status"
    t.index ["stock_transfer_template_id"], name: "index_stock_transfers_on_stock_transfer_template_id"
    t.index ["to_location_id"], name: "index_stock_transfers_on_to_location_id"
    t.index ["transferred_on"], name: "index_stock_transfers_on_transferred_on"
  end

  create_table "storefront_categories", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "company_id", null: false
    t.uuid "ingredient_category_id", null: false
    t.string "title", default: "", null: false
    t.string "title_ar", default: "", null: false
    t.text "description", default: "", null: false
    t.text "description_ar", default: "", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["company_id", "ingredient_category_id"], name: "idx_on_company_id_ingredient_category_id_7a105cdf8d", unique: true
    t.index ["company_id"], name: "index_storefront_categories_on_company_id"
    t.index ["ingredient_category_id"], name: "index_storefront_categories_on_ingredient_category_id"
  end

  create_table "storefront_listings", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "company_id", null: false
    t.uuid "ingredient_id", null: false
    t.string "slug", null: false
    t.string "title", default: "", null: false
    t.text "description", default: "", null: false
    t.boolean "published", default: true, null: false
    t.boolean "featured", default: false, null: false
    t.integer "position", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "title_ar", default: "", null: false
    t.text "description_ar", default: "", null: false
    t.index ["company_id", "ingredient_id"], name: "index_storefront_listings_on_company_id_and_ingredient_id", unique: true
    t.index ["company_id", "slug"], name: "index_storefront_listings_on_company_id_and_slug", unique: true
    t.index ["company_id"], name: "index_storefront_listings_on_company_id"
    t.index ["ingredient_id"], name: "index_storefront_listings_on_ingredient_id"
  end

  create_table "storefront_order_requests", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "company_id", null: false
    t.uuid "storefront_id", null: false
    t.uuid "location_id", null: false
    t.uuid "customer_id"
    t.uuid "delivery_area_id"
    t.uuid "shipping_company_id"
    t.uuid "sales_payment_method_id"
    t.uuid "customer_invoice_id"
    t.uuid "decided_by_id"
    t.string "status", default: "pending_review", null: false
    t.string "fulfillment", null: false
    t.string "payment_choice", null: false
    t.string "customer_name", null: false
    t.string "phone", null: false
    t.string "email"
    t.string "address"
    t.string "note"
    t.jsonb "cart", default: [], null: false
    t.jsonb "quote", default: {}, null: false
    t.integer "subtotal_cents", default: 0, null: false
    t.integer "delivery_fee_cents", default: 0, null: false
    t.integer "total_cents", default: 0, null: false
    t.string "token", null: false
    t.string "reject_reason"
    t.string "reject_note"
    t.datetime "decided_at"
    t.string "ip"
    t.string "user_agent"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.integer "payment_attempts", default: 0, null: false
    t.string "paymob_intention_id"
    t.string "paymob_order_id"
    t.string "paymob_transaction_id"
    t.datetime "paid_at"
    t.integer "paid_amount_cents"
    t.jsonb "payment_events", default: [], null: false
    t.string "attention_reason"
    t.text "attention_detail"
    t.jsonb "card_refunds", default: {}, null: false
    t.datetime "refund_started_at"
    t.integer "delivery_fee_discount_cents", default: 0, null: false
    t.index ["company_id", "phone"], name: "index_storefront_order_requests_on_company_id_and_phone"
    t.index ["company_id", "status", "created_at"], name: "idx_on_company_id_status_created_at_63272b4f25"
    t.index ["company_id"], name: "index_storefront_order_requests_on_company_id"
    t.index ["customer_id"], name: "index_storefront_order_requests_on_customer_id"
    t.index ["customer_invoice_id"], name: "index_storefront_order_requests_on_customer_invoice_id", unique: true
    t.index ["decided_by_id"], name: "index_storefront_order_requests_on_decided_by_id"
    t.index ["delivery_area_id"], name: "index_storefront_order_requests_on_delivery_area_id"
    t.index ["ip", "created_at"], name: "index_storefront_order_requests_on_ip_and_created_at"
    t.index ["location_id"], name: "index_storefront_order_requests_on_location_id"
    t.index ["paymob_transaction_id"], name: "index_storefront_order_requests_on_paymob_transaction_id", unique: true
    t.index ["sales_payment_method_id"], name: "index_storefront_order_requests_on_sales_payment_method_id"
    t.index ["shipping_company_id"], name: "index_storefront_order_requests_on_shipping_company_id"
    t.index ["storefront_id"], name: "index_storefront_order_requests_on_storefront_id"
    t.index ["token"], name: "index_storefront_order_requests_on_token", unique: true
  end

  create_table "storefront_pages", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "company_id", null: false
    t.uuid "storefront_id", null: false
    t.string "slot", null: false
    t.boolean "enabled", default: false, null: false
    t.string "title", default: "", null: false
    t.string "title_ar", default: "", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["company_id"], name: "index_storefront_pages_on_company_id"
    t.index ["storefront_id", "slot"], name: "index_storefront_pages_on_storefront_id_and_slot", unique: true
  end

  create_table "storefront_sections", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "company_id", null: false
    t.uuid "storefront_id", null: false
    t.string "section_type", null: false
    t.integer "position", default: 0, null: false
    t.boolean "enabled", default: true, null: false
    t.jsonb "settings", default: {}, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["company_id"], name: "index_storefront_sections_on_company_id"
    t.index ["storefront_id", "position"], name: "index_storefront_sections_on_storefront_id_and_position"
  end

  create_table "storefronts", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "company_id", null: false
    t.boolean "enabled", default: false, null: false
    t.string "subdomain"
    t.string "tagline", default: "", null: false
    t.text "about", default: "", null: false
    t.string "phone", default: "", null: false
    t.string "whatsapp_number", default: "", null: false
    t.string "email", default: "", null: false
    t.string "address", default: "", null: false
    t.boolean "show_prices", default: true, null: false
    t.string "seo_description", default: "", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "primary_color", default: "#b45309", null: false
    t.string "accent_color", default: "#1c1917", null: false
    t.string "font", default: "system", null: false
    t.string "header_style", default: "light", null: false
    t.boolean "announcement_enabled", default: false, null: false
    t.string "announcement_text", default: "", null: false
    t.string "announcement_text_ar", default: "", null: false
    t.string "announcement_url", default: "", null: false
    t.string "facebook_url", default: "", null: false
    t.string "instagram_url", default: "", null: false
    t.string "tiktok_url", default: "", null: false
    t.string "youtube_url", default: "", null: false
    t.string "tagline_ar", default: "", null: false
    t.text "about_ar", default: "", null: false
    t.string "seo_description_ar", default: "", null: false
    t.string "map_url", default: "", null: false
    t.string "custom_domain"
    t.boolean "orders_enabled", default: false, null: false
    t.uuid "web_rep_user_id"
    t.index "lower((custom_domain)::text)", name: "index_storefronts_on_lower_custom_domain", unique: true, where: "(custom_domain IS NOT NULL)"
    t.index "lower((subdomain)::text)", name: "index_storefronts_on_lower_subdomain", unique: true, where: "(subdomain IS NOT NULL)"
    t.index ["company_id"], name: "index_storefronts_on_company_id", unique: true
    t.index ["web_rep_user_id"], name: "index_storefronts_on_web_rep_user_id"
  end

  create_table "super_admin_users", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.string "name", null: false
    t.string "email", default: "", null: false
    t.string "encrypted_password", default: "", null: false
    t.datetime "remember_created_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["email"], name: "index_super_admin_users_on_email", unique: true
  end

  create_table "supplier_ingredients", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "supplier_id", null: false
    t.uuid "ingredient_id", null: false
    t.decimal "price_cents", precision: 24, scale: 10, default: "0.0", null: false
    t.boolean "preferred", default: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "vendor_product_name"
    t.string "vendor_sku"
    t.index ["ingredient_id"], name: "index_supplier_ingredients_on_ingredient_id"
    t.index ["supplier_id", "ingredient_id"], name: "index_supplier_ingredients_on_supplier_id_and_ingredient_id", unique: true
    t.index ["supplier_id"], name: "index_supplier_ingredients_on_supplier_id"
  end

  create_table "supplier_price_histories", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "supplier_id", null: false
    t.uuid "ingredient_id", null: false
    t.decimal "price_cents", precision: 24, scale: 10, null: false
    t.date "effective_date", null: false
    t.uuid "recorded_by_user_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.uuid "vendor_invoice_line_id"
    t.index ["ingredient_id"], name: "index_supplier_price_histories_on_ingredient_id"
    t.index ["recorded_by_user_id"], name: "index_supplier_price_histories_on_recorded_by_user_id"
    t.index ["supplier_id", "ingredient_id", "effective_date"], name: "index_supplier_price_histories_on_supplier_ingredient_date"
    t.index ["supplier_id"], name: "index_supplier_price_histories_on_supplier_id"
    t.index ["vendor_invoice_line_id"], name: "index_supplier_price_histories_on_vendor_invoice_line_id"
  end

  create_table "suppliers", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.string "name", null: false
    t.string "contact_name"
    t.string "email"
    t.string "phone"
    t.text "address"
    t.integer "lead_time_days", default: 1
    t.boolean "active", default: true
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.uuid "company_id", null: false
    t.uuid "treasury_id"
    t.boolean "skip_stock_alerts", default: false, null: false
    t.index ["company_id"], name: "index_suppliers_on_company_id"
    t.index ["name"], name: "index_suppliers_on_name"
    t.index ["treasury_id"], name: "index_suppliers_on_treasury_id"
  end

  create_table "tax_rates", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.string "name", null: false
    t.decimal "rate", precision: 5, scale: 4, null: false
    t.string "tax_category", null: false
    t.boolean "active", default: true, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.uuid "company_id", null: false
    t.index ["active"], name: "index_tax_rates_on_active"
    t.index ["company_id"], name: "index_tax_rates_on_company_id"
    t.index ["tax_category"], name: "index_tax_rates_on_tax_category"
  end

  create_table "ticket_categories", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "company_id", null: false
    t.string "key"
    t.string "name", null: false
    t.string "name_ar"
    t.boolean "active", default: true, null: false
    t.integer "position", default: 0, null: false
    t.uuid "default_handler_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["company_id", "key"], name: "index_ticket_categories_on_company_id_and_key", unique: true, where: "(key IS NOT NULL)"
    t.index ["company_id"], name: "index_ticket_categories_on_company_id"
    t.index ["default_handler_id"], name: "index_ticket_categories_on_default_handler_id"
  end

  create_table "ticket_comments", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "ticket_id", null: false
    t.uuid "user_id"
    t.string "kind", default: "comment", null: false
    t.text "body"
    t.jsonb "data", default: {}, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["ticket_id", "created_at"], name: "index_ticket_comments_on_ticket_id_and_created_at"
    t.index ["ticket_id"], name: "index_ticket_comments_on_ticket_id"
    t.index ["user_id"], name: "index_ticket_comments_on_user_id"
  end

  create_table "tickets", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "company_id", null: false
    t.integer "number", null: false
    t.uuid "customer_id", null: false
    t.uuid "customer_invoice_id"
    t.uuid "credit_note_id"
    t.uuid "ticket_category_id"
    t.string "priority", default: "normal", null: false
    t.string "status", default: "open", null: false
    t.string "subject", null: false
    t.text "description"
    t.uuid "assigned_user_id"
    t.uuid "opened_by_id", null: false
    t.datetime "resolved_at"
    t.datetime "closed_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["assigned_user_id"], name: "index_tickets_on_assigned_user_id"
    t.index ["company_id", "number"], name: "index_tickets_on_company_id_and_number", unique: true
    t.index ["company_id", "status"], name: "index_tickets_on_company_id_and_status"
    t.index ["company_id"], name: "index_tickets_on_company_id"
    t.index ["credit_note_id"], name: "index_tickets_on_credit_note_id"
    t.index ["customer_id"], name: "index_tickets_on_customer_id"
    t.index ["customer_invoice_id"], name: "index_tickets_on_customer_invoice_id"
    t.index ["opened_by_id"], name: "index_tickets_on_opened_by_id"
    t.index ["ticket_category_id"], name: "index_tickets_on_ticket_category_id"
  end

  create_table "treasuries", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.string "name", null: false
    t.string "treasury_type", null: false
    t.integer "balance_cents", default: 0, null: false
    t.integer "opening_balance_cents", default: 0, null: false
    t.boolean "active", default: true, null: false
    t.boolean "is_default", default: false, null: false
    t.integer "position", default: 0, null: false
    t.text "notes"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.uuid "company_id", null: false
    t.uuid "supplier_id"
    t.boolean "restricted", default: false, null: false
    t.uuid "customer_id"
    t.integer "account_code", null: false
    t.uuid "shipping_company_id"
    t.index ["active"], name: "index_treasuries_on_active"
    t.index ["company_id", "account_code"], name: "index_treasuries_on_company_id_and_account_code", unique: true
    t.index ["company_id", "name"], name: "index_treasuries_on_company_id_and_name", unique: true
    t.index ["company_id"], name: "index_treasuries_on_company_id"
    t.index ["customer_id"], name: "index_treasuries_on_customer_id"
    t.index ["shipping_company_id"], name: "index_treasuries_on_shipping_company_id"
    t.index ["supplier_id"], name: "index_treasuries_on_supplier_id"
  end

  create_table "treasury_transactions", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "treasury_id", null: false
    t.uuid "user_id", null: false
    t.integer "amount_cents", null: false
    t.string "kind", null: false
    t.string "description", null: false
    t.date "occurred_on", null: false
    t.string "source_record_type"
    t.uuid "source_record_id"
    t.integer "balance_after_cents", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.uuid "company_id", null: false
    t.index ["company_id"], name: "index_treasury_transactions_on_company_id"
    t.index ["kind"], name: "index_treasury_transactions_on_kind"
    t.index ["occurred_on"], name: "index_treasury_transactions_on_occurred_on"
    t.index ["source_record_type", "source_record_id"], name: "index_treasury_transactions_on_source"
    t.index ["treasury_id"], name: "index_treasury_transactions_on_treasury_id"
    t.index ["user_id"], name: "index_treasury_transactions_on_user_id"
  end

  create_table "treasury_transfers", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "from_treasury_id", null: false
    t.uuid "to_treasury_id", null: false
    t.uuid "user_id", null: false
    t.integer "amount_cents", null: false
    t.string "description", null: false
    t.date "occurred_on", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.uuid "company_id", null: false
    t.index ["company_id"], name: "index_treasury_transfers_on_company_id"
    t.index ["from_treasury_id"], name: "index_treasury_transfers_on_from_treasury_id"
    t.index ["occurred_on"], name: "index_treasury_transfers_on_occurred_on"
    t.index ["to_treasury_id"], name: "index_treasury_transfers_on_to_treasury_id"
    t.index ["user_id"], name: "index_treasury_transfers_on_user_id"
  end

  create_table "unit_rebase_runs", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "company_id", null: false
    t.uuid "user_id", null: false
    t.string "status", default: "queued", null: false
    t.jsonb "items", default: [], null: false
    t.jsonb "results", default: [], null: false
    t.datetime "started_at"
    t.datetime "finished_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["company_id", "created_at"], name: "index_unit_rebase_runs_on_company_id_and_created_at"
    t.index ["company_id"], name: "index_unit_rebase_runs_on_company_id"
    t.index ["user_id"], name: "index_unit_rebase_runs_on_user_id"
  end

  create_table "units", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "company_id", null: false
    t.string "name", null: false
    t.boolean "active", default: true, null: false
    t.boolean "system", default: false, null: false
    t.integer "position", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["company_id", "name"], name: "index_units_on_company_id_and_name", unique: true
    t.index ["company_id"], name: "index_units_on_company_id"
  end

  create_table "upsell_events", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "company_id", null: false
    t.uuid "order_id", null: false
    t.uuid "upsell_rule_id"
    t.uuid "menu_item_id", null: false
    t.uuid "modifier_id"
    t.uuid "user_id"
    t.uuid "location_id"
    t.datetime "accepted_at"
    t.integer "price_cents", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["company_id", "created_at"], name: "index_upsell_events_on_company_id_and_created_at"
    t.index ["company_id"], name: "index_upsell_events_on_company_id"
    t.index ["order_id", "upsell_rule_id"], name: "index_upsell_events_on_order_id_and_upsell_rule_id", unique: true
    t.index ["upsell_rule_id"], name: "index_upsell_events_on_upsell_rule_id"
    t.index ["user_id"], name: "index_upsell_events_on_user_id"
  end

  create_table "upsell_rules", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "company_id", null: false
    t.uuid "menu_item_id", null: false
    t.uuid "modifier_id"
    t.uuid "trigger_menu_item_ids", default: [], null: false, array: true
    t.integer "position", default: 0, null: false
    t.boolean "active", default: true, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.uuid "skip_menu_item_ids", default: [], null: false, array: true
    t.index ["company_id"], name: "index_upsell_rules_on_company_id"
    t.index ["menu_item_id"], name: "index_upsell_rules_on_menu_item_id"
    t.index ["modifier_id"], name: "index_upsell_rules_on_modifier_id"
  end

  create_table "user_locations", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "user_id", null: false
    t.uuid "location_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["location_id"], name: "index_user_locations_on_location_id"
    t.index ["user_id", "location_id"], name: "index_user_locations_on_user_id_and_location_id", unique: true
  end

  create_table "users", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.string "name", null: false
    t.string "role", default: "cashier", null: false
    t.string "email", default: "", null: false
    t.string "encrypted_password", default: "", null: false
    t.string "reset_password_token"
    t.datetime "reset_password_sent_at"
    t.datetime "remember_created_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.integer "hourly_rate_cents", default: 0, null: false
    t.boolean "active", default: true, null: false
    t.string "pin_digest"
    t.integer "monthly_salary_cents", default: 0, null: false
    t.string "payroll_access_token", null: false
    t.uuid "company_id", null: false
    t.uuid "role_id"
    t.boolean "all_locations", default: true, null: false
    t.uuid "assigned_treasury_id"
    t.integer "wages_account_code", null: false
    t.integer "balance_deduction_cents"
    t.integer "payroll_pin_failed_attempts", default: 0, null: false
    t.datetime "payroll_pin_locked_until"
    t.date "employment_start_on"
    t.date "employment_end_on"
    t.boolean "menu_trends_digest", default: true, null: false
    t.boolean "day_summary_email", default: true, null: false
    t.boolean "attendance_paid", default: true, null: false
    t.index ["active"], name: "index_users_on_active"
    t.index ["assigned_treasury_id"], name: "index_users_on_assigned_treasury_id"
    t.index ["company_id", "email"], name: "index_users_on_company_id_and_email", unique: true
    t.index ["company_id", "wages_account_code"], name: "index_users_on_company_id_and_wages_account_code", unique: true
    t.index ["company_id"], name: "index_users_on_company_id"
    t.index ["employment_end_on"], name: "index_users_on_employment_end_on"
    t.index ["employment_start_on"], name: "index_users_on_employment_start_on"
    t.index ["payroll_access_token"], name: "index_users_on_payroll_access_token", unique: true
    t.index ["reset_password_token"], name: "index_users_on_reset_password_token", unique: true
    t.index ["role_id"], name: "index_users_on_role_id"
  end

  create_table "vendor_credit_note_lines", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "vendor_credit_note_id", null: false
    t.uuid "ingredient_id", null: false
    t.uuid "unit_id"
    t.decimal "quantity", precision: 15, scale: 3, default: "0.0", null: false
    t.integer "unit_price_cents", default: 0, null: false
    t.integer "line_total_cents", default: 0, null: false
    t.integer "position", default: 0, null: false
    t.text "line_notes"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["ingredient_id"], name: "index_vendor_credit_note_lines_on_ingredient_id"
    t.index ["unit_id"], name: "index_vendor_credit_note_lines_on_unit_id"
    t.index ["vendor_credit_note_id"], name: "index_vendor_credit_note_lines_on_vendor_credit_note_id"
  end

  create_table "vendor_credit_notes", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "company_id", null: false
    t.uuid "supplier_id", null: false
    t.uuid "user_id", null: false
    t.string "credit_note_number", null: false
    t.date "credit_note_date", null: false
    t.string "status", default: "draft", null: false
    t.integer "total_cents", default: 0, null: false
    t.text "notes"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "kind", default: "goods_return", null: false
    t.uuid "location_id"
    t.uuid "vendor_invoice_id"
    t.datetime "voided_at"
    t.uuid "voided_by_id"
    t.index ["company_id", "credit_note_number"], name: "index_vendor_credit_notes_on_company_and_number", unique: true
    t.index ["company_id", "kind"], name: "index_vendor_credit_notes_on_company_id_and_kind"
    t.index ["company_id"], name: "index_vendor_credit_notes_on_company_id"
    t.index ["credit_note_date"], name: "index_vendor_credit_notes_on_credit_note_date"
    t.index ["location_id"], name: "index_vendor_credit_notes_on_location_id"
    t.index ["status"], name: "index_vendor_credit_notes_on_status"
    t.index ["supplier_id"], name: "index_vendor_credit_notes_on_supplier_id"
    t.index ["user_id"], name: "index_vendor_credit_notes_on_user_id"
    t.index ["vendor_invoice_id"], name: "index_vendor_credit_notes_on_vendor_invoice_id"
    t.index ["voided_by_id"], name: "index_vendor_credit_notes_on_voided_by_id"
  end

  create_table "vendor_invoice_lines", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "vendor_invoice_id", null: false
    t.uuid "ingredient_id", null: false
    t.decimal "quantity", precision: 15, scale: 3, null: false
    t.integer "unit_price_cents", null: false
    t.date "expires_on"
    t.string "batch_reference"
    t.text "line_notes"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.integer "line_total_cents", default: 0, null: false
    t.uuid "unit_id"
    t.integer "position", default: 0, null: false
    t.index ["ingredient_id"], name: "index_vendor_invoice_lines_on_ingredient_id"
    t.index ["unit_id"], name: "index_vendor_invoice_lines_on_unit_id"
    t.index ["vendor_invoice_id"], name: "index_vendor_invoice_lines_on_vendor_invoice_id"
  end

  create_table "vendor_invoice_payments", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "company_id", null: false
    t.uuid "vendor_invoice_id", null: false
    t.uuid "user_id", null: false
    t.uuid "treasury_id", null: false
    t.integer "amount_cents", null: false
    t.date "payment_date", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["company_id"], name: "index_vendor_invoice_payments_on_company_id"
    t.index ["payment_date"], name: "index_vendor_invoice_payments_on_payment_date"
    t.index ["treasury_id"], name: "index_vendor_invoice_payments_on_treasury_id"
    t.index ["user_id"], name: "index_vendor_invoice_payments_on_user_id"
    t.index ["vendor_invoice_id"], name: "index_vendor_invoice_payments_on_vendor_invoice_id"
  end

  create_table "vendor_invoices", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "company_id", null: false
    t.uuid "supplier_id", null: false
    t.uuid "user_id", null: false
    t.string "invoice_number", null: false
    t.date "invoice_date", null: false
    t.date "received_on", null: false
    t.string "payment_status", default: "unpaid", null: false
    t.integer "total_cents", default: 0, null: false
    t.text "notes"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.integer "amount_paid_cents", default: 0, null: false
    t.uuid "location_id"
    t.string "discount_type"
    t.decimal "discount_value", precision: 10, scale: 2
    t.text "discount_notes"
    t.integer "freight_amount_cents", default: 0, null: false
    t.boolean "draft", default: false, null: false
    t.uuid "import_shipment_id"
    t.integer "credit_applied_cents", default: 0, null: false
    t.integer "historical_settled_cents", default: 0, null: false
    t.datetime "historical_settled_at"
    t.uuid "historical_settled_by_id"
    t.index ["company_id", "draft"], name: "index_vendor_invoices_on_company_id_and_draft"
    t.index ["company_id", "supplier_id", "invoice_number"], name: "index_vendor_invoices_on_company_supplier_and_number", unique: true
    t.index ["company_id"], name: "index_vendor_invoices_on_company_id"
    t.index ["historical_settled_by_id"], name: "index_vendor_invoices_on_historical_settled_by_id"
    t.index ["import_shipment_id"], name: "index_vendor_invoices_on_import_shipment_id"
    t.index ["invoice_date"], name: "index_vendor_invoices_on_invoice_date"
    t.index ["location_id"], name: "index_vendor_invoices_on_location_id"
    t.index ["payment_status"], name: "index_vendor_invoices_on_payment_status"
    t.index ["supplier_id"], name: "index_vendor_invoices_on_supplier_id"
    t.index ["user_id"], name: "index_vendor_invoices_on_user_id"
  end

  create_table "vouchers", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "company_id", null: false
    t.string "direction", null: false
    t.string "number", null: false
    t.date "voucher_date", null: false
    t.uuid "treasury_id", null: false
    t.uuid "user_id", null: false
    t.bigint "amount_cents", null: false
    t.text "notes"
    t.string "counterparty"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.datetime "backfilled_at"
    t.string "purpose", default: "settlement", null: false
    t.datetime "voided_at"
    t.string "voided_reason"
    t.uuid "voided_by_id"
    t.uuid "replaced_by_id"
    t.string "party_type"
    t.uuid "party_id"
    t.uuid "expense_category_id"
    t.uuid "income_category_id"
    t.uuid "location_id"
    t.index ["backfilled_at"], name: "index_vouchers_on_backfilled_at"
    t.index ["company_id", "number"], name: "index_vouchers_on_company_id_and_number", unique: true
    t.index ["company_id"], name: "index_vouchers_on_company_id"
    t.index ["direction"], name: "index_vouchers_on_direction"
    t.index ["expense_category_id"], name: "index_vouchers_on_expense_category_id"
    t.index ["income_category_id"], name: "index_vouchers_on_income_category_id"
    t.index ["location_id"], name: "index_vouchers_on_location_id"
    t.index ["party_type", "party_id"], name: "index_vouchers_on_party"
    t.index ["purpose"], name: "index_vouchers_on_purpose"
    t.index ["replaced_by_id"], name: "index_vouchers_on_replaced_by_id"
    t.index ["treasury_id"], name: "index_vouchers_on_treasury_id"
    t.index ["voided_at"], name: "index_vouchers_on_voided_at"
    t.index ["voucher_date"], name: "index_vouchers_on_voucher_date"
  end

  create_table "whatsapp_accounts", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "company_id", null: false
    t.boolean "enabled", default: false, null: false
    t.string "phone_number_id"
    t.string "business_account_id"
    t.text "access_token"
    t.string "auth_template_name", default: "customer_login_code", null: false
    t.string "display_name"
    t.datetime "last_test_at"
    t.string "last_test_error"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["company_id"], name: "index_whatsapp_accounts_on_company_id", unique: true
  end

  create_table "workstations", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "company_id", null: false
    t.uuid "location_id", null: false
    t.string "name", null: false
    t.boolean "active", default: true, null: false
    t.uuid "receipt_printer_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["company_id", "active"], name: "index_workstations_on_company_id_and_active"
    t.index ["company_id"], name: "index_workstations_on_company_id"
    t.index ["location_id", "name"], name: "index_workstations_on_location_id_and_name", unique: true
    t.index ["location_id"], name: "index_workstations_on_location_id"
    t.index ["receipt_printer_id"], name: "index_workstations_on_receipt_printer_id"
  end

  add_foreign_key "accounting_integrations", "companies"
  add_foreign_key "active_storage_attachments", "active_storage_blobs", column: "blob_id"
  add_foreign_key "active_storage_variant_records", "active_storage_blobs", column: "blob_id"
  add_foreign_key "activity_comments", "users"
  add_foreign_key "attendance_statuses", "companies"
  add_foreign_key "audit_log_entries", "companies"
  add_foreign_key "audit_log_entries", "users"
  add_foreign_key "budgets", "companies"
  add_foreign_key "budgets", "expense_categories"
  add_foreign_key "bundle_items", "bundles"
  add_foreign_key "bundle_items", "ingredients"
  add_foreign_key "bundle_items", "product_families"
  add_foreign_key "bundles", "companies"
  add_foreign_key "cash_drawer_sessions", "companies"
  add_foreign_key "cash_drawer_sessions", "locations"
  add_foreign_key "cash_drawer_sessions", "treasuries"
  add_foreign_key "cash_drawer_sessions", "treasuries", column: "deposit_treasury_id"
  add_foreign_key "cash_drawer_sessions", "treasuries", column: "float_source_treasury_id"
  add_foreign_key "cash_drawer_sessions", "users"
  add_foreign_key "cash_drawer_sessions", "users", column: "closed_by_id"
  add_foreign_key "cash_drawer_sessions", "users", column: "shortage_charged_to_id"
  add_foreign_key "cash_drawer_sessions", "users", column: "shortage_waived_by_id"
  add_foreign_key "cash_drawer_sessions", "vouchers", column: "shortage_voucher_id"
  add_foreign_key "categories", "companies"
  add_foreign_key "cheapest_free_offers", "companies"
  add_foreign_key "cheapest_free_offers", "locations"
  add_foreign_key "combination_recipe_lines", "combination_recipes"
  add_foreign_key "combination_recipe_lines", "companies"
  add_foreign_key "combination_recipe_lines", "ingredients"
  add_foreign_key "combination_recipe_lines", "units"
  add_foreign_key "combination_recipes", "companies"
  add_foreign_key "combination_recipes", "menu_items"
  add_foreign_key "combo_items", "combos"
  add_foreign_key "combo_items", "menu_items"
  add_foreign_key "combos", "companies"
  add_foreign_key "company_settings", "companies"
  add_foreign_key "credit_note_bundles", "credit_notes"
  add_foreign_key "credit_note_bundles", "customer_invoice_bundles"
  add_foreign_key "credit_note_lines", "credit_note_bundles"
  add_foreign_key "customer_activities", "customers"
  add_foreign_key "customer_activities", "tickets", on_delete: :nullify
  add_foreign_key "customer_activities", "users"
  add_foreign_key "customer_addresses", "customers"
  add_foreign_key "customer_devices", "customers"
  add_foreign_key "customer_invoice_bundles", "bundles"
  add_foreign_key "customer_invoice_bundles", "customer_invoices"
  add_foreign_key "customer_invoice_lines", "customer_invoice_bundles"
  add_foreign_key "customer_invoice_lines", "product_families", column: "bundle_family_id"
  add_foreign_key "customer_invoice_payments", "companies"
  add_foreign_key "customer_invoice_payments", "customer_invoices"
  add_foreign_key "customer_invoice_payments", "sales_payment_methods"
  add_foreign_key "customer_invoice_payments", "users", column: "received_by_id"
  add_foreign_key "customer_invoice_payments", "users", column: "rejected_by_id"
  add_foreign_key "customer_invoice_payments", "vouchers"
  add_foreign_key "customer_invoices", "treasuries"
  add_foreign_key "customer_invoices", "users", column: "shipping_completed_by_id"
  add_foreign_key "customer_invoices", "users", column: "voided_by_id"
  add_foreign_key "customers", "companies"
  add_foreign_key "customers", "customers", column: "merged_into_id"
  add_foreign_key "customers", "users", column: "assigned_user_id"
  add_foreign_key "customers", "users", column: "blocked_by_id"
  add_foreign_key "customers", "users", column: "deleted_by_id"
  add_foreign_key "customers", "users", column: "merged_by_id"
  add_foreign_key "delivery_areas", "companies"
  add_foreign_key "delivery_areas", "locations"
  add_foreign_key "delivery_areas", "shipping_companies"
  add_foreign_key "digital_wallet_day_closes", "companies"
  add_foreign_key "digital_wallet_day_closes", "locations"
  add_foreign_key "digital_wallet_day_closes", "users", column: "recorded_by_id"
  add_foreign_key "discount_rules", "companies"
  add_foreign_key "drawer_shortage_reassignments", "cash_drawer_sessions"
  add_foreign_key "drawer_shortage_reassignments", "companies"
  add_foreign_key "drawer_shortage_reassignments", "users", column: "from_user_id"
  add_foreign_key "drawer_shortage_reassignments", "users", column: "reassigned_by_id"
  add_foreign_key "drawer_shortage_reassignments", "users", column: "to_user_id"
  add_foreign_key "drawer_shortage_reassignments", "vouchers", column: "new_voucher_id"
  add_foreign_key "drawer_shortage_reassignments", "vouchers", column: "old_voucher_id"
  add_foreign_key "expense_categories", "companies"
  add_foreign_key "expenses", "cash_drawer_sessions"
  add_foreign_key "expenses", "companies"
  add_foreign_key "expenses", "expense_categories"
  add_foreign_key "expenses", "locations"
  add_foreign_key "expenses", "treasuries"
  add_foreign_key "expenses", "users"
  add_foreign_key "fixed_asset_payments", "companies"
  add_foreign_key "fixed_asset_payments", "fixed_assets"
  add_foreign_key "fixed_asset_payments", "treasuries"
  add_foreign_key "fixed_asset_payments", "users"
  add_foreign_key "fixed_assets", "companies"
  add_foreign_key "fixed_assets", "locations"
  add_foreign_key "fixed_assets", "treasuries", column: "paid_from_treasury_id", on_delete: :restrict
  add_foreign_key "fixed_assets", "users", column: "recorded_by_id"
  add_foreign_key "gift_cards", "companies"
  add_foreign_key "income_categories", "companies"
  add_foreign_key "incomes", "companies"
  add_foreign_key "incomes", "income_categories"
  add_foreign_key "incomes", "locations"
  add_foreign_key "incomes", "treasuries"
  add_foreign_key "incomes", "users"
  add_foreign_key "ingredient_categories", "companies"
  add_foreign_key "ingredient_location_accesses", "ingredients"
  add_foreign_key "ingredient_location_accesses", "locations"
  add_foreign_key "ingredient_locations", "ingredients"
  add_foreign_key "ingredient_locations", "locations"
  add_foreign_key "ingredient_option_values", "ingredients"
  add_foreign_key "ingredient_option_values", "product_option_values"
  add_foreign_key "ingredient_option_values", "product_options"
  add_foreign_key "ingredient_units", "companies"
  add_foreign_key "ingredient_units", "ingredients"
  add_foreign_key "ingredient_units", "units"
  add_foreign_key "ingredients", "companies"
  add_foreign_key "ingredients", "expense_categories"
  add_foreign_key "ingredients", "ingredient_categories"
  add_foreign_key "ingredients", "locations", column: "supply_location_id", on_delete: :nullify
  add_foreign_key "ingredients", "product_families"
  add_foreign_key "ingredients", "units"
  add_foreign_key "ingredients", "units", column: "count_unit_id"
  add_foreign_key "inventory_snapshots", "companies"
  add_foreign_key "journal_entries", "companies"
  add_foreign_key "journal_entries", "journal_entries", column: "reversal_of_id"
  add_foreign_key "journal_entries", "locations"
  add_foreign_key "journal_entries", "users", column: "created_by_id"
  add_foreign_key "journal_entry_lines", "journal_entries"
  add_foreign_key "journal_entry_lines", "treasuries"
  add_foreign_key "loans", "companies"
  add_foreign_key "location_menu_items", "locations"
  add_foreign_key "location_menu_items", "menu_items"
  add_foreign_key "location_operating_days", "companies"
  add_foreign_key "location_operating_days", "locations"
  add_foreign_key "location_operating_days", "users", column: "closed_by_id"
  add_foreign_key "location_operating_days", "users", column: "opened_by_id"
  add_foreign_key "locations", "companies"
  add_foreign_key "locations", "expense_categories", column: "cash_short_expense_category_id"
  add_foreign_key "locations", "income_categories", column: "cash_over_income_category_id"
  add_foreign_key "locations", "treasuries", column: "cash_over_treasury_id"
  add_foreign_key "locations", "treasuries", column: "deposit_treasury_id"
  add_foreign_key "loyalty_transactions", "customers"
  add_foreign_key "loyalty_transactions", "orders"
  add_foreign_key "manufacturing_runs", "companies"
  add_foreign_key "manufacturing_runs", "locations"
  add_foreign_key "manufacturing_runs", "manufacturing_templates"
  add_foreign_key "manufacturing_runs", "units", column: "main_input_unit_id"
  add_foreign_key "manufacturing_runs", "users"
  add_foreign_key "manufacturing_runs", "users", column: "reversed_by_id"
  add_foreign_key "manufacturing_template_lines", "ingredients"
  add_foreign_key "manufacturing_template_lines", "manufacturing_templates"
  add_foreign_key "manufacturing_template_lines", "units"
  add_foreign_key "manufacturing_template_locations", "locations"
  add_foreign_key "manufacturing_template_locations", "manufacturing_templates"
  add_foreign_key "manufacturing_templates", "companies"
  add_foreign_key "manufacturing_templates", "ingredients", column: "main_ingredient_id"
  add_foreign_key "manufacturing_templates", "ingredients", column: "output_ingredient_id"
  add_foreign_key "manufacturing_templates", "units", column: "yield_unit_id"
  add_foreign_key "menu_item_modifier_groups", "menu_items"
  add_foreign_key "menu_item_modifier_groups", "modifier_groups"
  add_foreign_key "menu_item_modifier_groups", "modifiers", column: "standard_modifier_id", on_delete: :nullify
  add_foreign_key "menu_items", "categories"
  add_foreign_key "menu_items", "companies"
  add_foreign_key "menu_promos", "companies"
  add_foreign_key "menu_promos", "locations"
  add_foreign_key "menu_promos", "menu_items"
  add_foreign_key "menu_promos", "modifiers", on_delete: :cascade
  add_foreign_key "menu_visits", "companies"
  add_foreign_key "menu_visits", "locations"
  add_foreign_key "modifier_groups", "companies"
  add_foreign_key "modifier_recipes", "ingredients"
  add_foreign_key "modifier_recipes", "modifiers"
  add_foreign_key "modifier_recipes", "units"
  add_foreign_key "modifiers", "companies"
  add_foreign_key "modifiers", "modifier_groups"
  add_foreign_key "notifications", "companies"
  add_foreign_key "online_order_requests", "companies"
  add_foreign_key "online_order_requests", "customers"
  add_foreign_key "online_order_requests", "delivery_areas"
  add_foreign_key "online_order_requests", "locations"
  add_foreign_key "online_order_requests", "menu_visits", on_delete: :nullify
  add_foreign_key "online_order_requests", "orders"
  add_foreign_key "online_order_requests", "users", column: "created_by_id"
  add_foreign_key "online_order_requests", "users", column: "decided_by_id"
  add_foreign_key "online_payment_methods", "companies"
  add_foreign_key "online_payment_methods", "locations"
  add_foreign_key "option_presets", "companies"
  add_foreign_key "order_discounts", "cheapest_free_offers"
  add_foreign_key "order_discounts", "discount_rules"
  add_foreign_key "order_discounts", "menu_promos"
  add_foreign_key "order_discounts", "order_items"
  add_foreign_key "order_discounts", "orders"
  add_foreign_key "order_discounts", "users", column: "applied_by_id"
  add_foreign_key "order_events", "orders"
  add_foreign_key "order_events", "users"
  add_foreign_key "order_item_modifiers", "modifiers"
  add_foreign_key "order_item_modifiers", "order_items"
  add_foreign_key "order_items", "combos"
  add_foreign_key "order_items", "menu_items"
  add_foreign_key "order_items", "orders"
  add_foreign_key "orders", "cash_drawer_sessions", column: "delivery_fee_drawer_session_id"
  add_foreign_key "orders", "companies"
  add_foreign_key "orders", "customers"
  add_foreign_key "orders", "delivery_areas", on_delete: :nullify
  add_foreign_key "orders", "locations"
  add_foreign_key "orders", "users"
  add_foreign_key "orders", "users", column: "completed_by_id", on_delete: :nullify
  add_foreign_key "orders", "users", column: "delivered_by_id", on_delete: :nullify
  add_foreign_key "orders", "users", column: "picked_up_by_id", on_delete: :nullify
  add_foreign_key "orders", "users", column: "prep_started_by_id", on_delete: :nullify
  add_foreign_key "orders", "users", column: "ready_by_id", on_delete: :nullify
  add_foreign_key "orders", "users", column: "staff_meal_user_id"
  add_foreign_key "orders", "users", column: "unlocked_for_edit_by_id"
  add_foreign_key "orders", "workstations"
  add_foreign_key "overtime_rules", "companies"
  add_foreign_key "partners", "companies"
  add_foreign_key "payment_allocations", "companies"
  add_foreign_key "payment_gateway_accounts", "companies"
  add_foreign_key "payment_gateway_accounts", "sales_payment_methods"
  add_foreign_key "payment_method_treasuries", "companies"
  add_foreign_key "payment_method_treasuries", "treasuries"
  add_foreign_key "payments", "cash_drawer_sessions"
  add_foreign_key "payments", "companies"
  add_foreign_key "payments", "orders"
  add_foreign_key "payments", "users", column: "processed_by_user_id"
  add_foreign_key "payroll_adjustments", "companies"
  add_foreign_key "payroll_adjustments", "users"
  add_foreign_key "payroll_adjustments", "users", column: "recorded_by_id"
  add_foreign_key "payroll_advances", "companies"
  add_foreign_key "payroll_advances", "treasuries"
  add_foreign_key "payroll_advances", "users"
  add_foreign_key "payroll_advances", "users", column: "paid_by_id"
  add_foreign_key "payroll_advances", "vouchers", column: "converted_voucher_id"
  add_foreign_key "payroll_snapshots", "companies"
  add_foreign_key "payroll_snapshots", "treasuries"
  add_foreign_key "payroll_snapshots", "users"
  add_foreign_key "payroll_snapshots", "users", column: "finalized_by_id"
  add_foreign_key "payroll_snapshots", "vouchers", column: "payout_voucher_id"
  add_foreign_key "print_logs", "cash_drawer_sessions"
  add_foreign_key "print_logs", "orders"
  add_foreign_key "print_logs", "printers"
  add_foreign_key "print_logs", "workstations"
  add_foreign_key "printer_menu_items", "menu_items"
  add_foreign_key "printer_menu_items", "printers"
  add_foreign_key "printers", "companies"
  add_foreign_key "printers", "locations"
  add_foreign_key "product_families", "companies"
  add_foreign_key "product_families", "ingredient_categories"
  add_foreign_key "product_option_values", "product_options"
  add_foreign_key "product_options", "product_families"
  add_foreign_key "push_subscriptions", "companies"
  add_foreign_key "push_subscriptions", "users"
  add_foreign_key "receipt_logs", "orders"
  add_foreign_key "recipes", "ingredients"
  add_foreign_key "recipes", "menu_items"
  add_foreign_key "recipes", "units"
  add_foreign_key "sales_payment_method_approvers", "companies"
  add_foreign_key "sales_payment_method_approvers", "sales_payment_methods"
  add_foreign_key "sales_payment_method_approvers", "users"
  add_foreign_key "sales_payment_methods", "companies"
  add_foreign_key "sales_stage_accesses", "companies"
  add_foreign_key "sales_stage_accesses", "roles"
  add_foreign_key "shift_logs", "companies"
  add_foreign_key "shift_logs", "users"
  add_foreign_key "shipping_companies", "companies"
  add_foreign_key "staff_attendances", "attendance_statuses"
  add_foreign_key "staff_attendances", "companies"
  add_foreign_key "staff_attendances", "users"
  add_foreign_key "staff_attendances", "users", column: "recorded_by_id"
  add_foreign_key "staff_retirements", "companies"
  add_foreign_key "staff_retirements", "users"
  add_foreign_key "staff_retirements", "users", column: "retired_by_id"
  add_foreign_key "staff_retirements", "users", column: "successor_id"
  add_foreign_key "stock_adjustments", "ingredients"
  add_foreign_key "stock_adjustments", "locations"
  add_foreign_key "stock_adjustments", "stock_batches"
  add_foreign_key "stock_adjustments", "stock_transfers"
  add_foreign_key "stock_adjustments", "units"
  add_foreign_key "stock_adjustments", "users"
  add_foreign_key "stock_adjustments", "vendor_credit_notes"
  add_foreign_key "stock_batches", "ingredients"
  add_foreign_key "stock_batches", "locations"
  add_foreign_key "stock_batches", "suppliers"
  add_foreign_key "stock_batches", "vendor_invoice_lines"
  add_foreign_key "stock_take_items", "ingredients"
  add_foreign_key "stock_take_items", "stock_takes"
  add_foreign_key "stock_take_items", "units", column: "counted_unit_id"
  add_foreign_key "stock_takes", "companies"
  add_foreign_key "stock_takes", "locations"
  add_foreign_key "stock_takes", "suppliers"
  add_foreign_key "stock_takes", "users"
  add_foreign_key "stock_transfer_lines", "ingredients"
  add_foreign_key "stock_transfer_lines", "locations", column: "source_location_id"
  add_foreign_key "stock_transfer_lines", "stock_transfers"
  add_foreign_key "stock_transfer_lines", "units"
  add_foreign_key "stock_transfer_shipment_lines", "stock_transfer_lines"
  add_foreign_key "stock_transfer_shipment_lines", "stock_transfer_shipments"
  add_foreign_key "stock_transfer_shipments", "stock_transfers"
  add_foreign_key "stock_transfer_shipments", "users", column: "received_by_id"
  add_foreign_key "stock_transfer_shipments", "users", column: "reverted_by_id"
  add_foreign_key "stock_transfer_shipments", "users", column: "sent_by_id"
  add_foreign_key "stock_transfer_shipments", "users", column: "voided_by_id"
  add_foreign_key "stock_transfer_template_lines", "ingredients"
  add_foreign_key "stock_transfer_template_lines", "stock_transfer_templates"
  add_foreign_key "stock_transfer_template_lines", "units"
  add_foreign_key "stock_transfer_templates", "companies"
  add_foreign_key "stock_transfer_templates", "locations", column: "default_from_location_id"
  add_foreign_key "stock_transfer_templates", "locations", column: "default_to_location_id"
  add_foreign_key "stock_transfers", "companies"
  add_foreign_key "stock_transfers", "locations", column: "from_location_id"
  add_foreign_key "stock_transfers", "locations", column: "to_location_id"
  add_foreign_key "stock_transfers", "stock_transfer_templates", on_delete: :nullify
  add_foreign_key "stock_transfers", "users", column: "closed_short_by_id", on_delete: :restrict
  add_foreign_key "stock_transfers", "users", column: "received_by_id"
  add_foreign_key "stock_transfers", "users", column: "requested_by_id"
  add_foreign_key "stock_transfers", "users", column: "sent_by_id"
  add_foreign_key "storefront_categories", "companies"
  add_foreign_key "storefront_categories", "ingredient_categories"
  add_foreign_key "storefront_listings", "companies"
  add_foreign_key "storefront_listings", "ingredients"
  add_foreign_key "storefront_order_requests", "companies"
  add_foreign_key "storefront_order_requests", "customer_invoices"
  add_foreign_key "storefront_order_requests", "customers"
  add_foreign_key "storefront_order_requests", "delivery_areas"
  add_foreign_key "storefront_order_requests", "locations"
  add_foreign_key "storefront_order_requests", "sales_payment_methods"
  add_foreign_key "storefront_order_requests", "shipping_companies"
  add_foreign_key "storefront_order_requests", "storefronts"
  add_foreign_key "storefront_order_requests", "users", column: "decided_by_id"
  add_foreign_key "storefront_pages", "companies"
  add_foreign_key "storefront_pages", "storefronts"
  add_foreign_key "storefront_sections", "companies"
  add_foreign_key "storefront_sections", "storefronts"
  add_foreign_key "storefronts", "companies"
  add_foreign_key "storefronts", "users", column: "web_rep_user_id"
  add_foreign_key "supplier_ingredients", "ingredients"
  add_foreign_key "supplier_ingredients", "suppliers"
  add_foreign_key "supplier_price_histories", "ingredients"
  add_foreign_key "supplier_price_histories", "suppliers"
  add_foreign_key "supplier_price_histories", "users", column: "recorded_by_user_id"
  add_foreign_key "supplier_price_histories", "vendor_invoice_lines", on_delete: :nullify
  add_foreign_key "suppliers", "companies"
  add_foreign_key "suppliers", "treasuries"
  add_foreign_key "tax_rates", "companies"
  add_foreign_key "ticket_categories", "companies"
  add_foreign_key "ticket_categories", "users", column: "default_handler_id", on_delete: :nullify
  add_foreign_key "ticket_comments", "tickets"
  add_foreign_key "ticket_comments", "users"
  add_foreign_key "tickets", "companies"
  add_foreign_key "tickets", "credit_notes"
  add_foreign_key "tickets", "customer_invoices"
  add_foreign_key "tickets", "customers"
  add_foreign_key "tickets", "ticket_categories"
  add_foreign_key "tickets", "users", column: "assigned_user_id"
  add_foreign_key "tickets", "users", column: "opened_by_id"
  add_foreign_key "treasuries", "companies"
  add_foreign_key "treasury_transactions", "companies"
  add_foreign_key "treasury_transactions", "treasuries"
  add_foreign_key "treasury_transactions", "users"
  add_foreign_key "treasury_transfers", "companies"
  add_foreign_key "treasury_transfers", "treasuries", column: "from_treasury_id"
  add_foreign_key "treasury_transfers", "treasuries", column: "to_treasury_id"
  add_foreign_key "treasury_transfers", "users"
  add_foreign_key "unit_rebase_runs", "companies"
  add_foreign_key "unit_rebase_runs", "users"
  add_foreign_key "units", "companies"
  add_foreign_key "upsell_events", "companies"
  add_foreign_key "upsell_events", "locations"
  add_foreign_key "upsell_events", "menu_items"
  add_foreign_key "upsell_events", "modifiers"
  add_foreign_key "upsell_events", "orders"
  add_foreign_key "upsell_events", "upsell_rules", on_delete: :nullify
  add_foreign_key "upsell_events", "users"
  add_foreign_key "upsell_rules", "companies"
  add_foreign_key "upsell_rules", "menu_items"
  add_foreign_key "upsell_rules", "modifiers"
  add_foreign_key "user_locations", "locations"
  add_foreign_key "user_locations", "users"
  add_foreign_key "users", "companies"
  add_foreign_key "users", "roles"
  add_foreign_key "users", "treasuries", column: "assigned_treasury_id", on_delete: :nullify
  add_foreign_key "vendor_credit_note_lines", "ingredients"
  add_foreign_key "vendor_credit_note_lines", "units"
  add_foreign_key "vendor_credit_note_lines", "vendor_credit_notes"
  add_foreign_key "vendor_credit_notes", "companies"
  add_foreign_key "vendor_credit_notes", "locations"
  add_foreign_key "vendor_credit_notes", "suppliers"
  add_foreign_key "vendor_credit_notes", "users"
  add_foreign_key "vendor_credit_notes", "users", column: "voided_by_id"
  add_foreign_key "vendor_credit_notes", "vendor_invoices"
  add_foreign_key "vendor_invoice_lines", "ingredients"
  add_foreign_key "vendor_invoice_lines", "units"
  add_foreign_key "vendor_invoice_lines", "vendor_invoices"
  add_foreign_key "vendor_invoice_payments", "companies"
  add_foreign_key "vendor_invoice_payments", "treasuries"
  add_foreign_key "vendor_invoice_payments", "users"
  add_foreign_key "vendor_invoice_payments", "vendor_invoices"
  add_foreign_key "vendor_invoices", "companies"
  add_foreign_key "vendor_invoices", "locations"
  add_foreign_key "vendor_invoices", "suppliers"
  add_foreign_key "vendor_invoices", "users"
  add_foreign_key "vendor_invoices", "users", column: "historical_settled_by_id"
  add_foreign_key "vouchers", "companies"
  add_foreign_key "vouchers", "expense_categories"
  add_foreign_key "vouchers", "income_categories"
  add_foreign_key "vouchers", "locations"
  add_foreign_key "vouchers", "treasuries"
  add_foreign_key "vouchers", "users"
  add_foreign_key "vouchers", "users", column: "voided_by_id"
  add_foreign_key "vouchers", "vouchers", column: "replaced_by_id"
  add_foreign_key "workstations", "companies"
  add_foreign_key "workstations", "locations"
  add_foreign_key "workstations", "printers", column: "receipt_printer_id"
end
