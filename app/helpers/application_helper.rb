# frozen_string_literal: true

module ApplicationHelper
  # 1-based row number for table lists. Pass +pagy+ so pagination continues across pages.
  def table_row_number(index, pagy: nil)
    (pagy&.offset || 0) + index + 1
  end

  # Alternating row backgrounds — pairs with .table-zebra / .table-zebra-alt in application.css.
  def table_zebra_class
    "table-zebra"
  end

  def html_lang
    I18n.locale.to_s
  end

  # Digits-only WhatsApp number for support, from SUPPORT_WHATSAPP (nil when unset).
  def support_whatsapp_number
    ENV["SUPPORT_WHATSAPP"].to_s.gsub(/\D/, "").presence
  end

  # wa.me link to support, or nil when no number is configured.
  # `text` fills in the visitor's first message.
  def support_whatsapp_url(text: nil)
    number = support_whatsapp_number
    return unless number

    text ? "https://wa.me/#{number}?text=#{ERB::Util.url_encode(text)}" : "https://wa.me/#{number}"
  end

  # Clickable table header that toggles sort on `key`, preserving all other
  # query params (search, filters). Shows an arrow on the active column.
  # `path` and `base_params` default to the request's own, which is right for a
  # table rendered by a GET. Pass them explicitly where the table also re-renders
  # in response to a POST or PATCH — there the request carries neither.
  # `data` is passed to the link, e.g. to keep a Turbo-frame table in its frame.
  def sort_header_link(label, key, sort:, direction:, path: request.path, base_params: request.query_parameters, data: {})
    active = sort.to_s == key.to_s
    next_dir = (active && direction == "asc") ? "desc" : "asc"
    indicator = active ? (direction == "asc" ? "↑" : "↓") : ""
    query = base_params.stringify_keys.merge("sort" => key.to_s, "dir" => next_dir)
    link_to "#{path}?#{query.to_query}", data: data,
      class: "inline-flex items-center gap-1 hover:text-gray-900 #{'text-gray-900' if active}" do
      safe_join([label, tag.span(indicator, class: "text-amber-600")])
    end
  end

  # Sidebar brand: "<Company> Admin", derived from the current tenant's slug
  # (titleized for display). Falls back to the generic app name off-tenant.
  def admin_brand_name
    brand = Current.company&.slug.to_s.titleize.presence
    return t("app.admin_name") if brand.blank?

    t("app.admin_name_for", brand: brand, default: "#{brand} Admin")
  end

  def html_dir
    I18n.locale == :ar ? "rtl" : "ltr"
  end

  def rtl?
    html_dir == "rtl"
  end

  def accounting_nav_active?(*controller_names)
    controller_names.include?(controller.controller_name)
  end

  ACCOUNTING_REPORTS_GROUP       = %w[dashboard sales_reports delivery_area_reports stage_time_reports upsell_reports menu_funnels customer_insights food_costs menu_engineering menu_trends usage_reports ingredient_usage_reports tax_reports budgets financial_statements].freeze
  ACCOUNTING_SETUP_GROUP         = %w[expense_categories income_categories discount_rules audit_log].freeze
  ACCOUNTING_TRANSACTIONS_GROUP  = %w[expenses incomes shift_logs monthly_payroll attendance late_penalties cash_drawer digital_wallet_day_closes business_days].freeze
  ACCOUNTING_LEDGERS_GROUP       = %w[treasuries journal_entries chart_of_accounts fixed_assets partners loans].freeze

  INVENTORY_OPERATIONS_GROUP = %w[vendor_invoices vendor_credit_notes stock_transfers stock_transfer_templates stock_takes manufacturing_templates manufacturing_runs manufacturing_template_lines].freeze
  INVENTORY_SETUP_GROUP      = %w[suppliers ingredients product_families product_family_options product_family_variants option_presets variant_grouping ingredient_availabilities ingredient_categories units unit_conversions units_setup].freeze
  INVENTORY_REPORTS_GROUP    = %w[reports].freeze

  # What this user may do with products. Controllers check the same policy, so
  # a hidden control and a refused request never disagree.
  def inventory_permissions
    @inventory_permissions ||= InventoryPolicy.new(current_user, Ingredient)
  end

  def can_see_inventory_costs? = inventory_permissions.view_costs?
  def can_see_selling_prices? = inventory_permissions.view_prices?

  # Can this user edit the inventory setup (suppliers, categories, the units
  # list)? Reading those screens only needs inventory:view, so the add / edit /
  # delete controls are hidden behind this instead.
  def can_manage_inventory_settings?
    current_user&.can?("inventory:settings")
  end

  # Can this user take stock and work on supplier invoices, such as voiding one
  # that already landed? Adjusting and transferring have their own keys
  # (InventoryPolicy#adjust?, #transfer?). The controllers gate these on inventory:manage; the
  # buttons that reach them have to ask the same question, or they render for
  # someone whose click only earns an "unauthorized" flash.
  def can_manage_inventory_stock?
    current_user&.can?("inventory:manage")
  end

  def inventory_in_operations_group?
    INVENTORY_OPERATIONS_GROUP.include?(controller.controller_name)
  end

  def inventory_in_setup_group?
    INVENTORY_SETUP_GROUP.include?(controller.controller_name)
  end

  def inventory_in_reports_group?
    INVENTORY_REPORTS_GROUP.include?(controller.controller_name) &&
      controller.controller_path.start_with?("admin/inventory")
  end

  def accounting_in_reports_group?
    ACCOUNTING_REPORTS_GROUP.include?(controller.controller_name) &&
      controller.controller_path.start_with?("admin/accounting")
  end

  def accounting_in_setup_group?
    ACCOUNTING_SETUP_GROUP.include?(controller.controller_name)
  end

  def accounting_in_transactions_group?
    ACCOUNTING_TRANSACTIONS_GROUP.include?(controller.controller_name)
  end

  def accounting_in_ledgers_group?
    ACCOUNTING_LEDGERS_GROUP.include?(controller.controller_name)
  end

  def accounting_drawer_status(status)
    t("accounting.cash_drawer.statuses.#{status}", default: status.to_s.humanize)
  end

  def accounting_integration_status(status)
    t("accounting.integrations.statuses.#{status}", default: status.to_s.humanize)
  end

  def accounting_month_abbr(month)
    I18n.t("date.abbr_month_names")[month]
  end

  def accounting_expense_category_type(type)
    t("accounting.expense_categories.types.#{type}", default: type.to_s.humanize)
  end

  def accounting_income_category_type(type)
    t("accounting.income_categories.types.#{type}", default: type.to_s.humanize)
  end

  def accounting_treasury_type(type)
    t("accounting.treasuries.types.#{type}", default: type.to_s.humanize)
  end

  def accounting_treasury_transaction_kind(kind)
    t("accounting.treasuries.transaction_kinds.#{kind}", default: kind.to_s.humanize)
  end

  # "Sep 5 – Sep 11, 2026". Names both ends of the week: a Saturday→Friday week
  # (see config.beginning_of_week) reads wrong to anyone expecting a Monday
  # start unless the closing day is spelled out. Only the year is dropped from
  # the opening day — a bare day number reads as a price next to the totals.
  def treasury_week_label(week_start, week_end)
    "#{l(week_start, format: :day_month)} – #{l(week_end, format: :long)}"
  end

  # "≈ 0.26 gallon · 0.99 liter" — shows a base quantity in the ingredient's
  # alternate (purchase) units. Returns nil when there are no alternates.
  def ingredient_alt_unit_hint(ingredient, base_quantity)
    qty = base_quantity.to_d
    return if qty.zero? || ingredient.ingredient_units.none?

    parts = ingredient.ingredient_units.map do |iu|
      converted = number_with_precision(qty / iu.base_units_per_unit, precision: 2, strip_insignificant_zeros: true)
      "#{converted} #{ingredient_unit_label(iu.unit)}"
    end
    "≈ #{parts.join(" · ")}"
  end

  # A name a person can read for whatever a record came from.
  #
  # Views used to fall back to `record.to_s`, which on an ActiveRecord object is
  # its Ruby inspect — "#<VendorInvoicePayment:0x000077818411e4c8>" turned up on
  # the expense page in production. Nothing is worse than that, so anything
  # unrecognised falls back to the model name and its id instead.
  def source_record_label(type, id, record = nil)
    case type
    when "VendorInvoice"
      record&.invoice_number ? "#{t('activerecord.models.vendor_invoice', count: 1)} #{record.invoice_number}" : generic_source_label(type, id)
    when "VendorInvoicePayment"
      invoice = record&.vendor_invoice
      invoice ? "#{t('activerecord.models.vendor_invoice', count: 1)} #{invoice.invoice_number} — #{t('accounting.journal_entries.payment_label')}" : generic_source_label(type, id)
    when "Voucher"
      record&.number || generic_source_label(type, id)
    when "Order"
      record&.order_number ? "#{t('activerecord.models.order', count: 1)} ##{record.order_number}" : generic_source_label(type, id)
    when "Expense", "Income"
      record&.description.presence || generic_source_label(type, id)
    when "Location"
      record&.name.presence || generic_source_label(type, id)
    else
      generic_source_label(type, id)
    end
  end

  # Never an object inspect, and never a bare uuid on its own line.
  def generic_source_label(type, id)
    "#{type&.underscore&.humanize || t("shared.unknown", default: "Unknown")} ##{id.to_s.first(8)}"
  end

  # Returns the vendor invoice URL for an expense linked via VendorInvoicePayment, or nil.
  def expense_source_path(expense)
    return unless expense.source_record_type == "VendorInvoicePayment"
    payment = expense.source_record
    invoice = payment&.vendor_invoice
    admin_inventory_vendor_invoice_path(invoice) if invoice
  end

  # Returns the URL for a JE's source record, or nil if the source type has no show page.
  def journal_entry_source_path(je)
    case je.source_record_type
    when "VendorInvoice"
      admin_inventory_vendor_invoice_path(je.source_record_id)
    when "Voucher"
      admin_accounting_voucher_path(je.source_record_id)
    when "VendorInvoicePayment"
      payment = je.source_record
      invoice = payment&.vendor_invoice
      admin_inventory_vendor_invoice_path(invoice) if invoice
    when "Order"
      admin_order_path(je.source_record_id)
    when "Expense"
      admin_accounting_expense_path(je.source_record_id)
    when "Income"
      admin_accounting_income_path(je.source_record_id)
    end
  end

  # Returns a human-readable label for the JE's source record.
  def journal_entry_source_label(je)
    case je.source_record_type
    when "VendorInvoice"
      record = je.source_record
      record ? "#{t('activerecord.models.vendor_invoice', count: 1)} #{record.invoice_number}" : fallback_je_source_label(je)
    when "Voucher"
      record = je.source_record
      record ? record.number : fallback_je_source_label(je)
    when "VendorInvoicePayment"
      payment = je.source_record
      invoice = payment&.vendor_invoice
      invoice ? "#{t('activerecord.models.vendor_invoice', count: 1)} #{invoice.invoice_number} — #{t('accounting.journal_entries.payment_label')}" : fallback_je_source_label(je)
    when "Order"
      record = je.source_record
      record ? "#{t('activerecord.models.order', count: 1)} ##{record.order_number}" : fallback_je_source_label(je)
    when "Expense"
      record = je.source_record
      record&.description.presence || t("activerecord.models.expense", count: 1)
    when "Income"
      record = je.source_record
      record&.description.presence || t("activerecord.models.income", count: 1)
    else
      fallback_je_source_label(je)
    end
  end

  # Returns the URL for a transaction's linked source record, or nil if not linkable.
  def treasury_transaction_source_path(transaction)
    case transaction.source_record_type
    when "VendorInvoice"
      admin_inventory_vendor_invoice_path(transaction.source_record_id)
    when "Voucher"
      admin_accounting_voucher_path(transaction.source_record_id)
    when "VendorInvoicePayment"
      payment = transaction.source_record
      invoice = payment.vendor_invoice if payment
      admin_inventory_vendor_invoice_path(invoice) if invoice
    when "Expense"
      expense = transaction.source_record
      return unless expense&.source_record_type == "VendorInvoicePayment"
      payment = expense.source_record
      invoice = payment.vendor_invoice if payment
      admin_inventory_vendor_invoice_path(invoice) if invoice
    when "CustomerInvoice"
      admin_sales_customer_invoice_path(transaction.source_record_id)
    end
  end

  # A transfer's stored description names the counterparty treasury. When that
  # counterparty is a restricted treasury and the viewer isn't an owner/manager,
  # mask it so the reserve's existence/name isn't leaked on a visible ledger.
  def treasury_transaction_description(transaction, user = current_user)
    transfer = transaction.source_record
    if transaction.kind == "transfer" && transfer.is_a?(TreasuryTransfer) &&
       !(user&.owner? || user&.manager?) &&
       [transfer.from_treasury, transfer.to_treasury].any?(&:restricted?)
      return t("accounting.treasuries.masked_counterparty")
    end

    transaction.description
  end

  # Just the numeric amount of a base quantity expressed in the line's unit.
  # Used where the unit is shown in its own column.
  def transfer_line_amount(line, base_quantity)
    number_with_precision(line.in_line_unit(base_quantity), precision: 3, strip_insignificant_zeros: true)
  end

  # The line's (fixed) unit label — for a dedicated Unit column.
  # Transfer wording that mentions the order limit / counted balance has a
  # plain twin for companies that do not use those columns (distribution).
  def transfer_count_t(key, **opts)
    key = "#{key}_plain" unless Current.company.stock_transfer_count_columns?
    t(key, **opts)
  end

  # A template line's quantity is the order limit where transfers count stock,
  # and simply the quantity to transfer where they do not.
  def transfer_template_quantity_label
    key = Current.company.stock_transfer_count_columns? ? "order_limit" : "quantity"
    t("inventory.stock_transfer_templates.#{key}")
  end

  # Stock in the template line's own unit, so it reads against the line's
  # quantity; with its unit named when the line's unit no longer converts.
  def template_line_on_hand(line, base_quantity)
    quantity = line.ingredient.from_base(base_quantity, line.unit.presence || line.ingredient.unit)
    tag.span(format_stock_number(quantity), class: "tabular-nums", dir: "ltr")
  rescue ArgumentError
    stock_chip(base_quantity, line.ingredient.unit)
  end

  def transfer_line_unit_label(line)
    ingredient_unit_label(line.unit.presence || line.ingredient.unit)
  end

  # Splits a transfer's lines by the kitchen they leave from, the transfer's own
  # source first: [[location, lines], ...]. When nothing is dedicated elsewhere
  # it is one group with no location, so the page needs no heading.
  def group_transfer_lines_by_source(lines, transfer)
    lines = lines.to_a
    return [[nil, lines]] if lines.none?(&:source_location_id)

    lines.group_by(&:source_location)
      .sort_by { |location, _| [location.id == transfer.from_location_id ? 0 : 1, location.name] }
  end

  # Groups transfer / shipment line records by ingredient category (category
  # position, then name). Records without a category land in "Uncategorized".
  # Each record must respond to `ingredient`.
  def group_records_by_ingredient_category(records)
    Array(records).reject { |r| r.respond_to?(:marked_for_destruction?) && r.marked_for_destruction? }
      .group_by { |r| r.ingredient&.ingredient_category }
      .sort_by { |cat, _| IngredientCategory.grouping_sort_key(cat) }
      .map do |cat, items|
        sorted = items.sort_by do |r|
          position = r.respond_to?(:position) ? r.position : r.try(:stock_transfer_line)&.position
          [position.to_i, r.ingredient&.name.to_s.downcase]
        end
        [cat&.name.presence || t("inventory.stock_transfers.uncategorized"), sorted]
      end
  end

  # Like `group_records_by_ingredient_category`, but keeps each category's line
  # order as given (e.g. after a user-chosen sort on the template show page).
  def group_preserving_line_order_by_ingredient_category(records)
    Array(records).reject { |r| r.respond_to?(:marked_for_destruction?) && r.marked_for_destruction? }
      .group_by { |r| r.ingredient&.ingredient_category }
      .sort_by { |cat, _| IngredientCategory.grouping_sort_key(cat) }
      .map do |cat, items|
        [cat&.name.presence || t("inventory.stock_transfers.uncategorized"), items]
      end
  end

  def duplicate_ingredient_ids(lines)
    Array(lines).group_by(&:ingredient_id).filter_map { |id, group| id if id.present? && group.size > 1 }
  end

  def template_line_sort_key(line, sort)
    case sort.to_s
    when "order_limit"
      line.default_quantity.to_d
    when "ingredient"
      line.ingredient.name.to_s.downcase
    else
      [line.position.to_i, line.created_at.to_i]
    end
  end

  # Render a base-unit transfer quantity in the line's (fixed) unit, with the
  # base equivalent as a helper line when the unit differs from the base.
  def transfer_line_quantity(line, base_quantity)
    unit = line.unit.presence || line.ingredient.unit
    primary = "#{number_with_precision(line.in_line_unit(base_quantity), precision: 3, strip_insignificant_zeros: true)} #{ingredient_unit_label(unit)}"
    return primary unless line.unit.present? && line.unit != line.ingredient.unit

    base = "= #{number_with_precision(base_quantity, precision: 3, strip_insignificant_zeros: true)} #{ingredient_unit_label(line.ingredient.unit)}"
    safe_join([primary, tag.span(base, class: "block text-xs text-gray-500")])
  end

  def menu_item_tax_category(category)
    t("admin.menu_items.tax_categories.#{category}", default: category.to_s.humanize)
  end

  def format_tax_rate_percent(tax_rate)
    number_with_precision(tax_rate.rate_percent, precision: 2, strip_insignificant_zeros: true)
  end

  def chart_money_prefix
    Money.new(0).format(symbol: true, no_cents: true, locale: I18n.locale).gsub(/[\d.,\s\u00a0]/, "")
  end

  def admin_page_title(page_action = nil)
    page_action ||= action_name
    if controller_name == "reports"
      return t("admin.pages.reports.#{page_action}_title", default: page_action.humanize)
    end

    key = case page_action
          when "new" then "new"
          when "edit" then "edit"
          when "low_stock" then "low_stock"
          when "suggestions" then "suggestions"
          else "title"
          end
    scope = controller_path.delete_prefix("admin/").delete_prefix("inventory/").delete_prefix("accounting/")
    bt_t("admin.pages.#{scope}.#{key}", default: controller_name.humanize)
  end

  # Business-type-aware relabeling (step 5). A distribution company sees "Product"
  # where a restaurant sees "Ingredient", etc. Only a handful of high-visibility
  # labels are remapped; everything else falls through to the normal translation.
  BUSINESS_TERM_OVERRIDES = {
    "distribution" => {
      "inventory.tools.ingredients"              => "glossary.distribution.products",
      "inventory.tools.ingredient_categories"    => "glossary.distribution.product_categories",
      "admin.pages.ingredients.title"            => "glossary.distribution.products",
      "admin.pages.ingredient_categories.title"  => "glossary.distribution.product_categories",
      "inventory.ingredients.index.new_button"   => "glossary.distribution.new_product"
    }
  }.freeze

  def bt_t(key, **opts)
    override = BUSINESS_TERM_OVERRIDES.dig(Current.company&.business_type.to_s, key.to_s)
    override ? t(override, **opts) : t(key, **opts)
  end

  def locale_button_class(locale)
    base = "px-2.5 py-1.5 rounded-lg transition-colors"
    active = I18n.locale == locale
    active ? "#{base} bg-gray-900 text-white" : "#{base} text-gray-600 hover:bg-gray-100"
  end

  # Money.default_currency is :usd, so every render has to override the symbol.
  # Kept in one place so formatted amounts and chart axis labels can't disagree.
  MONEY_SYMBOL = "ج.م."

  def money_symbol
    MONEY_SYMBOL
  end

  # App-wide rule: views show bare numbers. The currency is a constant for the
  # whole system, so repeating "ج.م." on every cell is noise that costs column
  # width and makes tables harder to scan. Use this everywhere.
  def format_amount(cents) = ltr_number(plain_amount(cents))

  # The cost of one main unit, which can be a fraction of a piastre (a gram of
  # mayo is 0.0883): 4 decimals when 2 would round it, else 2.
  def format_unit_cost(cents)
    amount = (cents.to_d / 100).round(4)
    ltr_number(number_with_precision(amount, precision: amount == amount.round(2) ? 2 : 4, delimiter: ","))
  end

  # The amount as bare characters, for CSV files and anything else that is not
  # read on a page: no direction marks, so a spreadsheet sees a number.
  def plain_amount(cents)
    Money.new(cents || 0).format(locale: I18n.locale, symbol: false)
  end

  # An amount with the sign the page gives it: "+" money in, "−" money out.
  def with_sign(sign, text) = ltr_number("#{sign}#{text}")

  # Keeps a sign on the left of its number on Arabic pages. A sign has no
  # direction of its own, so there the browser would move it to the right.
  # Invisible marks rather than a tag: amounts also go into sentences, tooltips
  # and confirm messages. application.js drops them again when text is copied.
  LTR_ISOLATE = "\u2066"
  POP_ISOLATE = "\u2069"

  def ltr_number(text)
    return text unless rtl? && text.start_with?("-", "−", "+")

    "#{LTR_ISOLATE}#{text}#{POP_ISOLATE}"
  end

  # Copy-to-clipboard icon for a figure on a financial report. Copies the plain
  # number (no separators, no currency, minus sign for negatives) so it pastes
  # into Google Sheets or a calculator as a real number. Hidden until the row's
  # figure is hovered/focused, and never printed.
  def copy_amount_button(cents)
    plain = format("%.2f", Money.new(cents || 0).amount)
    label = t("actions.copy_number")
    tag.button type: "button",
      class: "print:hidden ms-1 inline-flex align-middle text-gray-300 hover:text-blue-600 focus:text-blue-600 " \
             "opacity-0 group-hover/copy:opacity-100 focus:opacity-100 transition-opacity cursor-pointer",
      title: label, aria: { label: label },
      data: { controller: "copy-number", copy_number_text_value: plain, action: "click->copy-number#copy" } do
      safe_join([
        tag.svg(tag.path(d: "M8 7v8a2 2 0 002 2h6M8 7V5a2 2 0 012-2h4.586a1 1 0 01.707.293l4.414 4.414a1 1 0 01.293.707V15a2 2 0 01-2 2h-2M8 7H6a2 2 0 00-2 2v10a2 2 0 002 2h8a2 2 0 002-2v-2",
                        "stroke-linecap": "round", "stroke-linejoin": "round", "stroke-width": "2"),
                class: "w-3.5 h-3.5", fill: "none", stroke: "currentColor", viewBox: "0 0 24 24",
                data: { copy_number_target: "copyIcon" }),
        tag.svg(tag.path(d: "M5 13l4 4L19 7", "stroke-linecap": "round", "stroke-linejoin": "round", "stroke-width": "2.5"),
                class: "w-3.5 h-3.5 hidden text-emerald-600", fill: "none", stroke: "currentColor", viewBox: "0 0 24 24",
                data: { copy_number_target: "doneIcon" })
      ])
    end
  end

  # format_amount plus a copy button. `text:` overrides the visible text when
  # the figure is shown differently from what should be copied (e.g. "(1,200)").
  def copyable_amount(cents, text: nil, money: false)
    text ||= money ? format_money(cents) : format_amount(cents)
    tag.span class: "group/copy inline-flex items-center whitespace-nowrap" do
      safe_join([text, copy_amount_button(cents)])
    end
  end

  # Only for the few places the currency has to be explicit: printed/exported
  # documents, a lone figure with no column header to name it, and anywhere the
  # reader might not be looking at a page that already establishes the currency.
  def format_money(cents)
    cents = cents || 0
    return plain_money(cents) unless cents.negative?

    # Sign first, then the symbol: beside the Arabic symbol it would be drawn on
    # the wrong side of the number, on English pages too.
    with_sign("-", plain_money(cents.abs))
  end

  # format_money as bare characters; see plain_amount.
  def plain_money(cents)
    Money.new(cents || 0).format(locale: I18n.locale, symbol: MONEY_SYMBOL)
  end

  # An Edit action that is always on screen. When editing is allowed it is a
  # plain link; otherwise it renders greyed out and explains why on hover, tap
  # or focus (same tooltip behaviour as info_tooltip_icon), so a missing button
  # never leaves the user guessing. aria-disabled rather than disabled: a
  # disabled button fires no mouse or focus events, so its tooltip could never open.
  def edit_button(path = nil, blocked_reason: nil)
    base = "inline-flex text-sm font-semibold px-4 py-2.5 rounded-xl border transition-colors"
    return link_to(t("actions.edit"), path, class: "#{base} text-gray-700 hover:bg-gray-100 border-gray-200") if blocked_reason.blank?

    tag.span class: "relative inline-flex", data: { controller: "tooltip" } do
      button = tag.button t("actions.edit"), type: "button",
        class: "#{base} text-gray-400 bg-gray-50 border-gray-200 cursor-not-allowed",
        aria: { disabled: true },
        data: {
          tooltip_target: "trigger",
          action: "mouseenter->tooltip#onMouseEnter mouseleave->tooltip#onMouseLeave " \
                   "focus->tooltip#onFocus blur->tooltip#onBlur click->tooltip#toggle"
        }
      panel = tag.span blocked_reason,
        role: "tooltip",
        class: "hidden absolute z-20 top-full mt-2 end-0 w-72 max-w-[80vw] rounded-xl border " \
               "border-gray-200 bg-white p-3 text-xs leading-relaxed text-gray-600 shadow-lg font-normal text-start",
        data: { tooltip_target: "panel" }
      button + panel
    end
  end

  # Attributes for a shared PIN input (branch edit/void-orders PIN, manager PIN).
  # Not type="password": browsers offer to save those, and a PIN saved on a shared
  # till can be read back from the browser's password manager by whoever uses it
  # next. A text input masked by CSS (.pin-mask) is never offered for saving; the
  # data attributes ask 1Password, LastPass, Bitwarden and Dashlane to skip it too.
  def pin_field_attributes(extra_class = nil)
    {
      type: "text",
      autocomplete: "off",
      autocorrect: "off",
      autocapitalize: "off",
      spellcheck: false,
      class: ["pin-mask", extra_class].compact.join(" "),
      data: { "1p-ignore" => "", lpignore: "true", bwignore: "", form_type: "other" }
    }
  end

  # A shared PIN input that no browser can remember: the visible, masked box has
  # no name and should get a fresh random id each render (pin_field_id), and the
  # value is posted from a hidden field (pin_field_controller.js). Pass the param
  # name as it should reach the server, e.g. :pin or "location[void_orders_pin]".
  def pin_field_tag(name, id: pin_field_id, **options)
    extra_class = options.delete(:class)
    visible = pin_field_attributes(extra_class)
              .deep_merge(data: { pin_field_target: "input", action: "input->pin-field#sync" })
    # A real block, not display: contents: the dialogs space their rows with
    # space-y-*, whose margin a contents box can't carry.
    tag.div(data: { controller: "pin-field" }) do
      hidden_field_tag(name, "", id: nil, data: { pin_field_target: "value" }) +
        tag.input(id: id, **options, **visible)
    end
  end

  # A new id every render, so form-autocomplete history never sees the same key
  # twice. Pass the same value to the label and to pin_field_tag.
  def pin_field_id
    "pin-#{SecureRandom.hex(6)}"
  end

  # Any action button that stays on screen when the rules refuse it: greyed out,
  # aria-disabled (not disabled, so the tooltip still opens) and explaining why on
  # hover, tap or focus. The block is the button's content (icon + label);
  # `padding` matches the buttons beside it.
  def blocked_action_button(reason, padding: "px-3 py-1.5", &block)
    tag.span class: "relative inline-flex", data: { controller: "tooltip" } do
      button = tag.button type: "button",
        class: "inline-flex items-center gap-1.5 text-sm font-semibold text-gray-400 #{padding} rounded-xl " \
               "border border-gray-200 bg-gray-50 cursor-not-allowed",
        aria: { disabled: true },
        data: {
          tooltip_target: "trigger",
          action: "mouseenter->tooltip#onMouseEnter mouseleave->tooltip#onMouseLeave " \
                   "focus->tooltip#onFocus blur->tooltip#onBlur click->tooltip#toggle"
        }, &block
      panel = tag.span reason,
        role: "tooltip",
        class: "hidden absolute z-20 top-full mt-2 end-0 w-72 max-w-[80vw] rounded-xl border " \
               "border-gray-200 bg-white p-3 text-xs leading-relaxed text-gray-600 shadow-lg font-normal text-start",
        data: { tooltip_target: "panel" }
      button + panel
    end
  end

  # A small "i" icon that reveals explanatory text next to a label — on hover
  # where the device supports it, on tap where it doesn't (see tooltip_controller.js).
  # For a short line of methodology text that would otherwise need its own
  # always-visible panel, e.g. beside a stat tile's title.
  def info_tooltip_icon(text)
    tag.span class: "relative inline-flex align-middle ms-1", data: { controller: "tooltip" } do
      button = tag.button type: "button",
        class: "text-gray-400 hover:text-gray-600 focus:outline-none focus:text-gray-600",
        aria: { label: t("shared.more_info") },
        data: {
          tooltip_target: "trigger",
          action: "mouseenter->tooltip#onMouseEnter mouseleave->tooltip#onMouseLeave " \
                   "focus->tooltip#onFocus blur->tooltip#onBlur click->tooltip#toggle"
        } do
        tag.svg class: "w-3.5 h-3.5", fill: "none", viewBox: "0 0 24 24", stroke: "currentColor", "stroke-width": 2 do
          tag.path "stroke-linecap": "round", "stroke-linejoin": "round",
            d: "M11.25 11.25l.041-.02a.75.75 0 011.063.852l-.708 2.836a.75.75 0 001.063.853l.041-.021M21 12a9 " \
               "9 0 11-18 0 9 9 0 0118 0zm-9-3.75h.008v.008H12V8.25z"
        end
      end
      # A <span>, not a <div>: this icon sits inside a <p> title, and a <div>
      # there would implicitly close the <p> per the HTML5 parsing rules,
      # hoisting the panel out of this wrapper and breaking the target lookup.
      # The panel resets what a table header passes down (nowrap, end-aligned,
      # wide letter spacing), or its text runs out of the bubble.
      panel = tag.span text,
        role: "tooltip",
        class: "hidden absolute z-20 top-full mt-2 start-0 w-64 max-w-[80vw] rounded-xl border " \
               "border-gray-200 bg-white p-3 text-xs leading-relaxed text-gray-600 shadow-lg normal-case font-normal " \
               "whitespace-normal text-start tracking-normal",
        data: { tooltip_target: "panel" }
      button + panel
    end
  end

  AUDIT_HISTORY_HIDDEN_FIELDS = %w[
    company_id source_record_id source_record_type ingredient_id
    combination_recipe_id modifier_ids bundle_id
    merged_records given_branch
  ].freeze

  # Recipe-style lines: the history names the line by its ingredient (see
  # audit_subject), since ingredient_id is hidden from the change list.
  AUDIT_INGREDIENT_LINE_TYPES = %w[
    Recipe ModifierRecipe CombinationRecipeLine ManufacturingTemplateLine BundleItem
  ].freeze

  AUDIT_HISTORY_ASSOCIATIONS = {
    "expense_category_id" => [ExpenseCategory, :name],
    "income_category_id" => [IncomeCategory, :name],
    "treasury_id" => [Treasury, :name],
    "user_id" => [User, :name],
    "role_id" => [Role, :name],
    "assigned_treasury_id" => [Treasury, :name],
    "category_id" => [Category, :name],
    "ingredient_category_id" => [IngredientCategory, :name],
    "unit_id" => [Unit, :name],
    "count_unit_id" => [Unit, :name],
    "product_family_id" => [ProductFamily, :name],
    "yield_unit_id" => [Unit, :name],
    "output_ingredient_id" => [Ingredient, :name],
    "main_ingredient_id" => [Ingredient, :name],
    "attendance_status_id" => [AttendanceStatus, :label_with_symbol],
    "location_id" => [Location, :name],
    "supply_location_id" => [Location, :name],
    "assigned_user_id" => [User, :name],
    "created_by_id" => [User, :name],
    "customer_id" => [Customer, :name],
    "opened_by_id" => [User, :name],
    "ticket_category_id" => [TicketCategory, :display_name],
    "customer_invoice_id" => [CustomerInvoice, :invoice_number],
    "credit_note_id" => [CreditNote, :credit_note_number]
  }.freeze

  # Product history leaves out the figures the reader may not see elsewhere.
  def audit_money_field_hidden?(audit, field)
    # AuditLogEntry rows (attendance, payroll…) duck-type an audit without an
    # auditable_type, and never hold product money.
    return false unless audit.respond_to?(:auditable_type)

    case [audit.auditable_type, field]
    in ["Ingredient", "cost_per_unit_cents" | "cost_source"] | ["SupplierIngredient", "price_cents"]
      !can_see_inventory_costs?
    in ["Ingredient", "selling_price_cents"]
      !can_see_selling_prices?
    else
      false
    end
  end

  def audit_history_rows(audit)
    changes = audit.audited_changes
    return [] if changes.blank?

    changes.filter_map do |field, value|
      field = field.to_s
      next if AUDIT_HISTORY_HIDDEN_FIELDS.include?(field) || audit_money_field_hidden?(audit, field)

      label = t("accounting.audit_history.fields.#{field}", default: field.humanize)
      # location_access_changed stores the same [from, to] pairs as a normal
      # update, but under its own action so the history can say what happened.
      if %w[update location_access_changed].include?(audit.action.to_s) && value.is_a?(Array) && value.size == 2
        {
          label: label,
          kind: :update,
          from: format_audit_history_value(field, value[0]),
          to: format_audit_history_value(field, value[1])
        }
      else
        {
          label: label,
          kind: :set,
          value: format_audit_history_value(field, value.is_a?(Array) ? value.last : value)
        }
      end
    end
  end

  # What a child row's audit is about, shown under its action: the ingredient
  # of a recipe line, the options of a combination recipe ("Double · Spicy"),
  # or both for a combination line. nil for a record's own audits.
  def audit_subject(audit)
    return unless audit.respond_to?(:auditable_type)

    type = audit.auditable_type
    combo = nil
    if type == "CombinationRecipe"
      combo = Array(audit_recorded_value(audit, "modifier_ids"))
    elsif type == "CombinationRecipeLine"
      recipe_id = audit_recorded_value(audit, "combination_recipe_id")
      recipe = recipe_id && CombinationRecipe.unscoped.find_by(id: recipe_id)
      combo = recipe ? recipe.modifier_ids : Array(Audited::Audit.where(auditable_type: "CombinationRecipe", auditable_id: recipe_id)
        .where(action: %w[create destroy]).pick(:audited_changes)&.dig("modifier_ids"))
    end
    # On a group's history: which option a change, or a recipe line, belongs to.
    if type == "Modifier"
      return audit_recorded_value(audit, "name")
    elsif type == "ModifierRecipe"
      combo_name = Modifier.unscoped.find_by(id: audit.associated_id)&.name
    elsif type == "ManufacturingTemplateLocation"
      return Location.unscoped.find_by(id: audit_recorded_value(audit, "location_id"))&.name
    end
    combo_label = combo && t("accounting.audit_history.combination", options: Modifier.unscoped.where(id: combo).pluck(:name).sort.join(" · "))
    return combo_label unless AUDIT_INGREDIENT_LINE_TYPES.include?(type)

    ingredient_id = audit_recorded_value(audit, "ingredient_id")
    ingredient = ingredient_id && Ingredient.unscoped.find_by(id: ingredient_id)&.name
    [combo_label || combo_name, ingredient].compact.join(" — ").presence
  end

  # A field's value on the audited record: from this audit's changes (a create
  # or destroy holds every field), else the live record, else the record's
  # create/destroy audit — for a line already deleted.
  def audit_recorded_value(audit, field)
    value = audit.audited_changes&.dig(field)
    value = value.last if audit.action.to_s == "update" && value.is_a?(Array) && value.size == 2 && field != "modifier_ids"
    return value if value.present?

    value = audit.auditable.try(field) if audit.auditable_type.safe_constantize
    return value if value.present?

    Audited::Audit.where(auditable_type: audit.auditable_type, auditable_id: audit.auditable_id)
      .where(action: %w[create destroy]).pick(:audited_changes)&.dig(field)
  end

  def format_audit_history_value(field, value)
    return t("accounting.shared.em_dash") if value.nil? || value == ""

    if AUDIT_HISTORY_ASSOCIATIONS.key?(field)
      klass, attr = AUDIT_HISTORY_ASSOCIATIONS.fetch(field)
      record = klass.unscoped.find_by(id: value)
      return record ? record.public_send(attr) : t("accounting.shared.em_dash")
    end

    case field
    when /_cents\z/
      format_money(value.to_i)
    when /\A.*_date\z/, "reversed_at"
      begin
        time = value.is_a?(String) ? Time.zone.parse(value) : value
        time ? l(time.to_date, format: :default) : t("accounting.shared.em_dash")
      rescue ArgumentError, TypeError
        value.to_s
      end
    else
      case value
      when true then t("accounting.audit_history.boolean.true")
      when false then t("accounting.audit_history.boolean.false")
      else
        human = t("accounting.audit_history.values.#{field}.#{value}", default: nil)
        human.presence || value.to_s
      end
    end
  end

  # A date with its weekday beside it, small and muted: "18-12-2026 الجمعة".
  # The weekday is read from the date (or time) passed in, so it always matches
  # what is shown. format: is any l() format. plain: true gives bare text, for a
  # sentence or a chart label. nil in, nil out.
  def date_with_day(date, format: :default, plain: false)
    return if date.nil?

    text = l(date, format: format)
    day = t("date.abbr_day_names")[date.wday]
    return "#{text} #{day}" if plain

    tag.span(safe_join([text, " ", tag.span(day, class: "text-xs font-normal text-gray-500")]), class: "whitespace-nowrap")
  end

  # The operating day currently in progress (day boundary shifted to the
  # per-company business-day cutoff hour). Use instead of Date.current in views
  # that mean "today's business day".
  def business_today
    BusinessDay.today
  end

  def order_status_class(status)
    case status
    when "completed" then "bg-green-100 text-green-800"
    when "cancelled" then "bg-red-100 text-red-800"
    when "ready" then "bg-blue-100 text-blue-800"
    when "in_progress" then "bg-yellow-100 text-yellow-800"
    when "submitted" then "bg-indigo-100 text-indigo-800"
    else "bg-gray-100 text-gray-700"
    end
  end

  def order_status_border_class(status)
    case status
    when "completed" then "border-green-200"
    when "cancelled" then "border-red-200"
    when "ready" then "border-blue-200"
    when "in_progress" then "border-yellow-200"
    when "submitted" then "border-indigo-200"
    else "border-gray-200"
    end
  end

  def payment_status_class(status)
    case status
    when "completed" then "bg-green-100 text-green-800"
    when "refunded" then "bg-gray-100 text-gray-700"
    when "partially_refunded" then "bg-amber-100 text-amber-900"
    when "pending" then "bg-yellow-100 text-yellow-800"
    when "failed" then "bg-red-100 text-red-800"
    else "bg-gray-100 text-gray-700"
    end
  end

  def payment_status_border_class(status)
    case status
    when "completed" then "border-green-200"
    when "refunded" then "border-gray-200"
    when "partially_refunded" then "border-amber-200"
    when "pending" then "border-yellow-200"
    when "failed" then "border-red-200"
    else "border-gray-200"
    end
  end

  # An empty date is kept: on the orders list it means every day, while no date
  # means today.
  def admin_orders_filter_params
    filters = params.permit(:date, :sort, :dir, q: {}).to_h
    filters.compact_blank.merge(filters.slice("date"))
  end

  def order_status_label(status)
    I18n.t("order.statuses.#{status}", default: status.to_s.humanize)
  end

  # "Deleted 16 December 2026 by Mona" for a soft-deleted customer.
  def customer_deleted_label(customer)
    date = l(customer.deleted_at.to_date, format: :long)
    return t("customers.deletion.deleted_on", date: date) unless customer.deleted_by

    t("customers.deletion.deleted_on_by", date: date, name: customer.deleted_by.name)
  end

  def customer_loyalty_points_label(points)
    t("customers.loyalty_points", count: points.to_i)
  end

  def order_type_label(order_type)
    I18n.t("order.types.#{order_type}", default: order_type.to_s.humanize)
  end

  def user_role_label(role)
    I18n.t("user.roles.#{role}", default: role.to_s.humanize)
  end

  def payment_method_label(method)
    I18n.t("payment.methods.#{method}", default: method.to_s.humanize)
  end

  def payment_method_change_error(error)
    return I18n.t("flash.pos.invalid_payment_method") if error == :invalid_method

    I18n.t("flash.pos.payment_method_change_errors.#{error}")
  end

  def order_payment_methods_label(order)
    methods = order.payments
      .select { |payment| payment.status == "completed" }
      .map(&:payment_method)
      .uniq
    return tag.span(t("accounting.shared.em_dash"), class: "text-gray-400") if methods.empty?

    methods.map { |method| payment_method_label(method) }.join(", ")
  end

  def payment_status_label(status)
    I18n.t("payment.statuses.#{status}", default: status.to_s.humanize)
  end

  def order_event_type_label(event_type)
    I18n.t("order.event_types.#{event_type}", default: event_type.to_s.humanize)
  end

  def order_payment_summary(order)
    if order.status.in?(%w[draft cancelled])
      return tag.span("—", class: "text-gray-400")
    end
    if order.fully_paid?
      return tag.span(t("order.payment.paid"), class: "text-green-700 text-xs font-medium")
    end
    if order.amount_due_cents.positive?
      return tag.span(t("order.payment.due", amount: format_money(order.amount_due_cents)), class: "text-amber-700 text-xs font-medium")
    end

    tag.span(t("order.payment.paid"), class: "text-green-700 text-xs font-medium")
  end

  def pos_order_item_form_data
    { data: { turbo_stream: true } }
  end

  def ingredient_stock_row_class(ingredient_or_status)
    status = ingredient_or_status.respond_to?(:stock_status) ? ingredient_or_status.stock_status : ingredient_or_status
    case status
    when :out then "bg-red-50"
    when :low then "bg-red-50"
    when :near then "bg-yellow-50"
    else ""
    end
  end

  # Active items this supplier is the main vendor of: the rows of its
  # ingredients tab. Counted in Ruby so a preloaded list costs no query per row.
  def main_vendor_item_count(supplier)
    supplier.supplier_ingredients.count { |link| link.preferred? && link.ingredient.active? }
  end

  def supplier_ingredient_price_dollars(link)
    return nil if link.price_cents.zero? && link.new_record?

    ::Inventory::UnitCost.for_form(link.price_cents)
  end

  def ingredient_cost_dollars(ingredient)
    return nil if ingredient.cost_per_unit_cents.zero? && ingredient.new_record?

    ::Inventory::UnitCost.for_form(ingredient.cost_per_unit_cents)
  end

  def ingredient_stock_level_percent(ingredient)
    return 100 if ingredient.reorder_threshold.zero?

    [(ingredient.quantity_on_hand / ingredient.reorder_threshold * 100).round, 0].max
  end

  def ingredient_stock_bar_class(ingredient)
    case ingredient.stock_status
    when :out then "bg-red-500"
    when :low then "bg-red-500"
    when :near then "bg-amber-500"
    else "bg-green-500"
    end
  end

  def ingredient_expiring_label(ingredient, days: StockBatch::EXPIRING_SOON_DAYS)
    cutoff = Date.current + days.days
    date = ingredient.stock_batches
      .select { |b| b.quantity_remaining.to_d.positive? && b.expires_on.present? && b.expires_on <= cutoff }
      .min_by(&:expires_on)&.expires_on
    return unless date

    t("inventory.ingredients.expires_on", date: l(date, format: :short))
  end

  def ingredient_unit_label(unit)
    t("inventory.unit_labels.#{unit}", default: unit.to_s)
  end

  # A main-unit stock figure the way people count it: whole packs, then what is
  # left in each smaller unit — "7 كرتونة + 7 كيس + 9 قطعة", "12 كيس", "4 قطعة".
  # Falls back to the plain figure when the ingredient has no pack unit.
  def format_stock(ingredient, quantity)
    stock_parts_text(stock_parts(ingredient, quantity))
  end

  # A main-unit figure in the ingredient's count unit (stock adjustments, user's
  # rule 2026-11-27): "2 كيس", "-2 كيس + 3 قطعة"; the main unit when the count
  # unit is blank or is the main unit. signed: adds "+" to increases.
  def format_stock_in_count_unit(ingredient, quantity, signed: false)
    stock_parts_text(stock_parts_in_count_unit(ingredient, quantity), signed: signed && quantity.to_d.positive?)
  end

  # Stock counted in one particular pack: "83 كيس + 4 قطعة" for the 12-bag row.
  def format_stock_in_pack(ingredient, quantity, ingredient_unit)
    stock_parts_text(stock_parts_in_pack(ingredient, quantity, ingredient_unit))
  end

  # ── Chip versions ─────────────────────────────────────────────────────────
  # Same figures as the format_stock* helpers, as HTML: each number stands on
  # its own and each unit sits in a small grey chip. Owners often put a count
  # inside the unit name ("بالته ١٢"), so "126 بالته ١٢" was hard to read; with
  # the unit boxed, the number outside the chip is always the quantity (user's
  # choice 2026-11-27). Use these wherever HTML can go; keep the text versions
  # for tooltips, confirm messages, CSV and translations.
  # wrap: for a table with several quantity columns, where one long unit name
  # would otherwise push the last columns off the screen.
  def stock_chips(ingredient, quantity, signed: false, wrap: false)
    stock_parts_chips(stock_parts(ingredient, quantity), signed: signed && quantity.to_d.positive?, wrap: wrap)
  end

  def stock_chips_in_count_unit(ingredient, quantity, signed: false)
    stock_parts_chips(stock_parts_in_count_unit(ingredient, quantity), signed: signed && quantity.to_d.positive?)
  end

  def stock_chips_in_pack(ingredient, quantity, ingredient_unit)
    stock_parts_chips(stock_parts_in_pack(ingredient, quantity, ingredient_unit))
  end

  # The whole figure in the main unit, never split into packs: "10,500 جرام".
  def stock_chips_in_base_unit(ingredient, quantity)
    stock_chip(quantity, ingredient.unit)
  end

  # One number in one unit, for figures that aren't split into packs (batch
  # remaining, recipe quantity, the main-unit total under a pack figure).
  def stock_chip(quantity, unit)
    stock_parts_chips([[format_stock_number(quantity), ingredient_unit_label(unit)]])
  end

  # A stock figure as a small two-column table: one line per unit, numbers under
  # numbers, units under units, then the main-unit total below a thin line when
  # the lines above don't already say it. Every line of a negative figure carries
  # its own minus, so no brackets are needed. For table cells where the chip
  # version is too dense to scan (stock take, user's choice 2026-12-16).
  def stock_sub_table(parts, total: nil, note: nil, number_class: nil)
    negative, parts = negative_stock_parts(parts)
    parts = parts.map { |number, unit| ["-#{number}", unit] } if negative
    line = ->(number, unit, number_css, unit_css) {
      [tag.span(tag.span(number, dir: "ltr"), class: "text-end #{number_css}"), tag.span(unit, class: "text-start #{unit_css}")]
    }

    rows = parts.flat_map { |number, unit| line.(number, unit, "font-semibold #{number_class}", "text-gray-500 font-normal") }
    if total && parts != [total]
      rows << tag.span("", class: "col-span-2 my-0.5 border-t border-gray-300", data: { testid: "base-total" })
      rows.concat(line.(*total, "text-xs text-gray-500 font-normal", "text-xs text-gray-500 font-normal"))
    end
    rows << tag.span(note, class: "col-span-2 text-start text-xs text-gray-500 font-normal") if note

    tag.div(safe_join(rows),
      class: "ml-auto grid w-40 grid-cols-[minmax(3.5rem,max-content)_minmax(0,1fr)] items-baseline gap-x-2 gap-y-0.5 tabular-nums whitespace-normal")
  end

  def stock_total_part(ingredient, quantity)
    [format_stock_number(quantity), ingredient_unit_label(ingredient.unit)]
  end

  # A saved count, broken into units like the expected figure beside it. What
  # was typed is noted when neither the lines nor the total show it (5.2 cartons).
  def stock_take_counted_sub_table(item, note_typed: true)
    ingredient = item.ingredient
    typed = [format_stock_number(item.counted_quantity), ingredient_unit_label(item.entry_unit)]
    total = stock_total_part(ingredient, item.base_counted_quantity)
    parts = stock_parts_biggest_first(ingredient, item.base_counted_quantity)
    parts = [typed] if parts == [total]
    note = t("inventory.stock_takes.show.typed_count", count: typed.join(" ")) if note_typed && parts != [typed] && typed != total

    stock_sub_table(parts, total: total, note: note)
  end

  # A recipe line's quantity in the same number + unit chip as stock figures,
  # kept to 4 decimals (recipe lines can hold 0.0005 of a pack). signed: a
  # leading "+" on an addition (option recipes); a removal keeps its "-".
  def recipe_quantity_chip(quantity, unit, signed: false)
    number = number_with_precision(quantity, precision: 4, strip_insignificant_zeros: true, delimiter: ",")
    stock_parts_chips([[number, ingredient_unit_label(unit)]], signed: signed && quantity.to_d.positive?)
  end

  # A recipe quantity's number and unit as two cells' contents, so a column of
  # recipe lines reads with numbers under numbers and units under units.
  def recipe_quantity_number(quantity, signed: false)
    number = number_with_precision(quantity, precision: 4, strip_insignificant_zeros: true, delimiter: ",")
    number = "+#{number}" if signed && quantity.to_d.positive?
    tag.span(number, class: "tabular-nums", dir: "ltr")
  end

  def recipe_unit_chip(unit)
    tag.span(ingredient_unit_label(unit), class: STOCK_UNIT_CHIP_CLASS)
  end

  # [[number, unit label], ...] — the pieces every stock figure is built from.
  # A nil unit label means a bare number (a column already headed with the unit).
  def stock_parts(ingredient, quantity)
    pack = ingredient.display_pack_unit_record
    if pack.nil? || pack.base_units_per_unit.to_d < 1
      return [[format_stock_number(quantity), ingredient_unit_label(ingredient.unit)]]
    end

    stock_parts_in_pack(ingredient, quantity, pack)
  end

  # From the ingredient's biggest unit down, whatever its count unit is.
  def stock_parts_biggest_first(ingredient, quantity)
    biggest = ingredient.ingredient_units.max_by { |iu| iu.base_units_per_unit.to_d }
    return [stock_total_part(ingredient, quantity)] if biggest.nil? || biggest.base_units_per_unit.to_d < 1

    stock_parts_in_pack(ingredient, quantity, biggest)
  end

  def stock_parts_in_count_unit(ingredient, quantity)
    count = ingredient.default_count_unit
    row = ingredient.ingredient_units.detect { |iu| iu.unit == count } if count != ingredient.unit
    return stock_parts_in_pack(ingredient, quantity, row) if row

    [[format_stock_number(quantity), ingredient_unit_label(ingredient.unit)]]
  end

  def stock_parts_in_pack(ingredient, quantity, ingredient_unit)
    factor = ingredient_unit.base_units_per_unit.to_d
    return [[format_stock_in(ingredient, quantity, ingredient_unit.unit), nil]] if factor < 1

    ingredient.split_into_units(quantity, ingredient_unit).map do |count, unit|
      [format_stock_number(count), ingredient_unit_label(unit)]
    end
  end

  def stock_parts_text(parts, signed: false)
    negative, parts = negative_stock_parts(parts)
    text = parts.map { |number, unit| [number, unit].compact.join(" ") }.join(" + ")
    return "-(#{text})" if negative

    signed ? "+#{text}" : text
  end

  # A negative figure in more than one unit: split_into_units puts the minus on
  # the first part only, so "-9 شيكارة + 1 شيكارة ٥ + 500 جرام" read as if the
  # later parts were added on. Returns [true, parts without that minus] so the
  # whole figure can be bracketed: "-(9 … + 1 … + 500 …)". A single negative
  # part stays as it is ("-7 كيس").
  def negative_stock_parts(parts)
    first = parts.first&.first.to_s
    return [false, parts] unless parts.size > 1 && first.start_with?("-")

    [true, [[first.delete_prefix("-"), parts.first.last], *parts.drop(1)]]
  end

  # The number keeps the surrounding colour and size (red/green deltas, big stat
  # figures); the chip is fixed small grey so it never competes with it.
  STOCK_UNIT_CHIP_CLASS = "inline-flex items-center rounded-full border border-gray-200 bg-gray-100 " \
    "px-2 py-0.5 text-xs font-medium leading-none text-gray-600 whitespace-nowrap"
  STOCK_UNIT_CHIP_WRAP_CLASS = "inline-flex items-center rounded-lg border border-gray-200 bg-gray-100 " \
    "px-2 py-0.5 text-xs font-medium leading-tight text-gray-600 text-start"

  # Each number + its chip is one unbreakable piece, so a narrow column never
  # drops the unit onto the line below its number; a long figure can only wrap
  # at the "+" between pieces.
  # wrap: lets a long unit name break inside its chip, still beside its number.
  def stock_parts_chips(parts, signed: false, wrap: false)
    negative, parts = negative_stock_parts(parts)
    signed = false if negative
    pieces = parts.each_with_index.map do |(number, unit), index|
      shown = signed && index.zero? ? "+#{number}" : number
      tag.span(class: "inline-flex items-center gap-1.5 #{"whitespace-nowrap" unless wrap}".strip) do
        safe_join([
          tag.span(shown, class: "tabular-nums whitespace-nowrap", dir: "ltr"),
          (tag.span(unit, class: wrap ? STOCK_UNIT_CHIP_WRAP_CLASS : STOCK_UNIT_CHIP_CLASS) if unit),
          # In the last piece, so the bracket never drops onto a line of its own.
          (tag.span(")", class: "tabular-nums") if negative && index == parts.size - 1)
        ].compact)
      end
    end
    pieces = safe_join(pieces, tag.span("+", class: "text-gray-400"))
    pieces = safe_join([tag.span("-(", class: "tabular-nums"), pieces]) if negative
    tag.span(pieces, class: "inline-flex flex-wrap items-center gap-x-1.5 gap-y-1 align-middle")
  end

  # The same figure in one unit only (a column headed with that unit).
  def format_stock_in(ingredient, quantity, unit)
    format_stock_number(ingredient.from_base(quantity, unit))
  rescue ArgumentError
    format_stock_number(quantity)
  end

  def format_stock_number(quantity)
    number_with_precision(quantity, precision: 3, strip_insignificant_zeros: true, delimiter: ",")
  end

  def format_purchase_request_qty(quantity, whole_units: false)
    precision = whole_units ? 0 : 3
    number_with_precision(quantity, precision: precision, strip_insignificant_zeros: true)
  end

  # Render a stock adjustment's delta in the unit it was entered (system
  # adjustments are base-unit), with a base-unit helper line when they differ.
  # Returns the Rails path to the source document that triggered this adjustment,
  # or nil when no linkable source exists (manual, waste, cycle count, etc.).
  # The page of the document behind a stock movement — order, invoice, credit
  # note, production run, stock take, transfer, the other ingredient of a
  # consolidation, the cleared location — or nil for a hand-made adjustment.
  def stock_adjustment_source_path(adjustment)
    if (source = adjustment.source)
      stock_document_path(source)
    elsif adjustment.stock_transfer
      admin_inventory_stock_transfer_path(adjustment.stock_transfer)
    elsif adjustment.vendor_credit_note
      stock_document_path(adjustment.vendor_credit_note)
    elsif (invoice = adjustment.stock_batch&.vendor_invoice_line&.vendor_invoice)
      stock_document_path(invoice)
    end
  end

  # Documents whose page is money throughout, closed without inventory:view_costs.
  def cost_document?(document)
    document.is_a?(VendorInvoice) || document.is_a?(VendorCreditNote)
  end

  # The page of a document that moves stock, or nil for one with no page.
  def stock_document_path(document)
    return if cost_document?(document) && !can_see_inventory_costs?

    case document
    when Order then admin_order_path(document)
    when CustomerInvoice then admin_sales_customer_invoice_path(document)
    when CreditNote then admin_sales_credit_note_path(document)
    when ManufacturingRun then admin_inventory_manufacturing_run_path(document)
    when StockTake then admin_inventory_stock_take_path(document)
    when VendorInvoice then admin_inventory_vendor_invoice_path(document)
    when VendorCreditNote then admin_inventory_vendor_credit_note_path(document)
    when StockTransfer then admin_inventory_stock_transfer_path(document)
    when Ingredient then admin_inventory_ingredient_path(document)
    when Location then admin_location_path(document)
    end
  end

  # How a stock document is named in a list: its number, or for a stock take
  # (which has none) its business day.
  def stock_document_label(document)
    case document
    when VendorInvoice, CustomerInvoice then document.invoice_number
    when VendorCreditNote, CreditNote then document.credit_note_number
    when ManufacturingRun then document.run_number
    when StockTransfer then document.transfer_number
    when Order then document.order_number.presence || t("accounting.shared.em_dash")
    when StockTake then l(document.business_date || document.created_at.to_date)
    when Ingredient, Location then document.name
    end
  end

  # One line of text saying where a batch came from (an Inventory::BatchSources
  # entry), for the CSV.
  def stock_batch_source_text(source)
    kind = stock_batch_source_kind(source)
    detail = source.document ? stock_document_label(source.document) : source.reference
    detail = nil if source.kind == "resync"
    [kind, detail].compact.join(" ")
  end

  def stock_batch_source_kind(source)
    case source.kind
    when nil then nil
    when "resync" then t("inventory.ingredients.batches.source_resync")
    else inventory_adjustment_type_label(source.kind)
    end
  end

  # Document numbers people type into a hand-made adjustment's reason
  # ("…لاثبات فاتورة VI-2026-00360"), with the record and page each one opens.
  STOCK_REASON_DOCUMENTS = {
    "VCN" => [:VendorCreditNote, :credit_note_number, :admin_inventory_vendor_credit_note_path],
    "VI" => [:VendorInvoice, :invoice_number, :admin_inventory_vendor_invoice_path],
    "ST" => [:StockTransfer, :transfer_number, :admin_inventory_stock_transfer_path],
    "SI" => [:CustomerInvoice, :invoice_number, :admin_sales_customer_invoice_path],
    "CN" => [:CreditNote, :credit_note_number, :admin_sales_credit_note_path],
    "MFG" => [:ManufacturingRun, :run_number, :admin_inventory_manufacturing_run_path]
  }.freeze
  STOCK_REASON_DOCUMENT_PATTERN = /(?<![A-Za-z0-9-])(VCN|VI|ST|SI|CN|MFG)-\d{4}(?:-\d+)+(?![0-9-])/

  # A movement's reason as links: the whole reason opens its source document
  # when the movement has one; otherwise any document number written in it
  # opens that document. Plain text when nothing matches.
  def stock_adjustment_reason(adjustment, source_path = stock_adjustment_source_path(adjustment))
    notes = adjustment.reason_notes.to_s
    link_class = "text-amber-700 hover:text-amber-900 hover:underline"
    return link_to(notes, source_path, class: link_class) if source_path

    parts = []
    last = 0
    notes.to_enum(:scan, STOCK_REASON_DOCUMENT_PATTERN).each do
      match = Regexp.last_match
      path = stock_reason_document_path(match[1], match[0])
      next unless path

      parts << notes[last...match.begin(0)] << link_to(match[0], path, class: link_class)
      last = match.end(0)
    end
    return notes if parts.empty?

    safe_join(parts << notes[last..])
  end

  def stock_reason_document_path(prefix, number)
    @stock_reason_document_paths ||= {}
    @stock_reason_document_paths.fetch(number) do
      model, column, route = STOCK_REASON_DOCUMENTS.fetch(prefix)
      record = model.to_s.constantize.find_by(column => number)
      hidden = cost_document?(record) && !can_see_inventory_costs?
      @stock_reason_document_paths[number] = record && !hidden ? public_send(route, record) : nil
    end
  end

  # [label, id] options for the current company's active units.
  def company_unit_options
    Current.company.units.active.ordered.map { |u| [ingredient_unit_label(u.name), u.id] }
  end

  # Options for the promo form's menu-item picker. Names collide across categories,
  # so the category and item code are searchable and shown under the name.
  def menu_item_search_options(menu_items)
    menu_items.map do |item|
      hints = [item.category&.name, item.code].compact_blank.uniq
      option = { value: item.id, label: item.name }
      if hints.any?
        option[:keywords] = hints.join(" ")
        option[:aliases] = hints
      end
      option
    end.to_json
  end

  # { menu_item_id => [{ id:, label: }] } for the promo form's choice select.
  def menu_item_choice_options(menu_items)
    menu_items.each_with_object({}) do |item, map|
      choices = item.modifier_groups.flat_map do |group|
        group.modifiers.map do |modifier|
          label = "#{group.name} – #{modifier.name}"
          label += " (#{with_sign("+", format_amount(modifier.price_adjustment_cents))})" if modifier.price_adjustment_cents.positive?
          label += " — #{t('menu.modifiers.inactive_badge')}" unless modifier.active?
          { id: modifier.id, label: label }
        end
      end
      map[item.id] = choices if choices.any?
    end
  end

  # codes: true adds each product's code (`code`): searchable, shown before the
  # name, and an exact code typed in the box lists that product first.
  def ingredient_search_options(ingredients, vendor_aliases: false, codes: false)
    ingredients.map do |ingredient|
      option = { value: ingredient.id, label: ingredient.name }
      option[:code] = ingredient.code if codes && ingredient.code.present?
      if vendor_aliases
        names = ingredient.supplier_ingredients
                          .flat_map { |si| [si.vendor_product_name, si.vendor_sku] }
                          .compact_blank.uniq
        if names.any?
          option[:keywords] = names.join(" ") # extra searchable text, not shown as the label
          option[:aliases] = names            # shown as a muted sub-line in the dropdown
        end
      end
      option
    end.to_json
  end

  # Ingredient picker options grouped under their category: sorted by the
  # categories' own order (IngredientCategory.grouping_sort_key), then by name,
  # each option carrying `group` so searchable-select draws a header whenever
  # the group changes. Search still matches the ingredient name, and the
  # category name too, so typing a category lists everything in it.
  def grouped_ingredient_search_options(ingredients)
    uncategorized = t("shared.searchable_select.uncategorized")
    ingredients
      .sort_by { |i| [*IngredientCategory.grouping_sort_key(i.ingredient_category), i.name.to_s.downcase] }
      .map do |ingredient|
        group = ingredient.ingredient_category&.name.presence || uncategorized
        { value: ingredient.id, label: ingredient.name, group: group, keywords: group }
      end.to_json
  end

  # One option of the credit note's invoice picker: number · customer · total,
  # findable by the customer's phones and old-system code too. Built the same
  # way for the options the form ships with and for the server search.
  def credit_note_invoice_option(invoice)
    customer = invoice.customer
    hints = [customer&.phone, customer&.phone_secondary, customer&.legacy_code].compact_blank
    { value: invoice.id,
      label: [invoice.invoice_number, customer&.display_name, format_amount(invoice.total_cents)].compact.join(" · "),
      keywords: hints.join(" "),
      # The credit note form keeps the invoice list to the picked customer.
      customer_id: invoice.customer_id }
  end

  # Options for a searchable customer picker. Selling to walk-in customers through
  # the invoice form puts the whole customer base in one control, so it has to be
  # searchable by phone and old-system code as well as by name.
  def customer_search_options(customers)
    customers.map do |customer|
      option = { value: customer.id, label: customer.display_name }
      hints = [customer.phone, customer.phone_secondary, customer.legacy_code].compact_blank
      if hints.any?
        option[:keywords] = hints.join(" ")
        option[:aliases] = hints
      end
      option
    end.to_json
  end

  def shipping_company_search_options(shipping_companies)
    shipping_companies.map { |sc| { value: sc.id, label: sc.name } }.to_json
  end

  # ingredient_id => { id, name, position } for client-side category grouping on transfer forms.
  def ingredient_categories_json(ingredients)
    ingredients.to_h do |ingredient|
      cat = ingredient.ingredient_category
      [
        ingredient.id,
        {
          id: cat&.id,
          name: cat&.name.presence || t("inventory.stock_transfers.uncategorized"),
          position: cat ? cat.position.to_i : 999_999
        }
      ]
    end.to_json
  end

  # Flat searchable options from AccountListService's grouped [[label, value], ...] lists.
  def journal_entry_account_search_options(account_groups)
    account_groups.flat_map { |_group, options| options }.map do |label, value|
      { value: value, label: label }
    end.to_json
  end

  def stock_location_option_label(location)
    "#{location.name} (#{t("admin.locations.type_#{location.location_type}")})"
  end

  def inventory_tool_link_class(active)
    base = "px-3 py-1.5 rounded-lg text-sm font-medium border transition-colors"
    active ? "#{base} bg-gray-900 text-white border-gray-900" : "#{base} bg-white text-gray-700 border-gray-200 hover:border-gray-300 hover:bg-gray-50"
  end

  def admin_section_tab_class(active)
    base = "inline-flex items-center px-4 py-3 text-sm font-medium border-b-2 -mb-px transition-colors whitespace-nowrap"
    if active
      "#{base} border-amber-600 text-amber-800"
    else
      "#{base} border-transparent text-gray-500 hover:text-gray-900 hover:border-gray-300"
    end
  end

  # Count pill rendered inside an admin section tab, so the queue size is
  # visible without clicking through.
  def admin_tab_count(count, active: false)
    tone = active ? "bg-amber-100 text-amber-900" : "bg-gray-100 text-gray-600"
    tag.span(count.to_i, class: "ms-2 text-xs font-semibold tabular-nums px-1.5 py-0.5 rounded-md #{tone}")
  end

  # One tab of the POS header: an icon always, the label only when the header
  # (an @container) is wide enough. icon_path is a 24x24 outline SVG path.
  def pos_nav_tab(label, path, active, icon_path, badge: nil)
    base = "inline-flex items-center gap-1.5 px-2.5 py-1.5 rounded-lg text-sm font-semibold whitespace-nowrap transition-colors"
    classes = active ? "#{base} bg-gray-900 text-white" : "#{base} text-gray-600 hover:bg-gray-100"
    icon = tag.svg(class: "w-5 h-5 shrink-0", fill: "none", stroke: "currentColor", viewBox: "0 0 24 24", aria: { hidden: true }) do
      tag.path("stroke-linecap": "round", "stroke-linejoin": "round", "stroke-width": "2", d: icon_path)
    end
    link_to path, class: classes, title: label, aria: { label: label, current: (active ? "page" : nil) } do
      icon + tag.span(label, class: "hidden @xl:inline") + badge.to_s
    end
  end

  # Pending self-orders for the register's branch, for the "Online" tab badge.
  # nil when the branch doesn't take online orders and has none waiting (no tab).
  def pos_online_pending_count(location)
    return nil if location.nil?

    count = OnlineOrderRequest.where(location: location).waiting.count
    location.online_ordering_enabled? || location.call_center_enabled? || count.positive? ? count : nil
  end

  # Call-center requests at the branch nobody has answered for a while (they never
  # expire, so the badge shows them as late instead).
  def pos_online_late_count(location)
    return 0 if location.nil?

    OnlineOrderRequest.where(location: location).waiting.call_center
                      .where(created_at: ..(Time.current - OnlineOrderRequest::ESCALATE_AFTER)).count
  end

  # Nav badges that nudge a cashier to finish orders through the shift instead of
  # leaving 100+ for closing time. Counts are for the cashier's current drawer, the
  # same set My Shift and the close guard use. nil when there is no drawer yet.
  # Colour rises with the backlog: [amber from, red from]. They never move: motion
  # on the POS means an online order is waiting (pos/online_order_requests/_alert).
  POS_NUDGE_THRESHOLDS = {
    paid_to_complete: [10, 25],
    unpaid: [5, 10]
  }.freeze

  def pos_shift_nudge_counts(location)
    return @pos_shift_nudge_counts if defined?(@pos_shift_nudge_counts)

    drawer = current_user&.current_drawer_session(location: location) if location
    @pos_shift_nudge_counts = drawer && {
      paid_to_complete: drawer.paid_unfinished_orders_count,
      unpaid: drawer.unpaid_placed_orders_count
    }
  end

  def pos_nudge_badge(kind, count)
    return if count.to_i.zero?

    amber_from, red_from = POS_NUDGE_THRESHOLDS.fetch(kind)
    colour = if count >= red_from then "bg-rose-600 text-white"
             elsif count >= amber_from then "bg-amber-500 text-white"
             else "bg-gray-200 text-gray-800"
             end
    label = t("nav.nudge.#{kind}", count: count)
    tag.span(count, title: label, aria: { label: label }, data: { testid: "pos-nudge-#{kind.to_s.dasherize}" },
             class: "inline-flex min-w-[1.25rem] h-5 items-center justify-center rounded-full px-1.5 text-[11px] font-bold tabular-nums #{colour}")
  end

  def pos_viewport_min_h_class
    "min-h-full"
  end

  def pos_viewport_h_class
    "h-full"
  end

  def pos_category_pill_class(active: false)
    base = "pos-category-btn px-4 py-2 rounded-xl text-sm font-semibold border shrink-0 transition-colors md:w-full md:text-start md:py-3 md:leading-snug"
    if active
      "#{base} bg-gray-900 text-white border-gray-900 hover:bg-gray-800 hover:text-white"
    else
      "#{base} bg-white text-gray-700 border-gray-200 hover:bg-stone-100 hover:text-gray-800"
    end
  end

  POS_INPUT_CLASS = "w-full min-h-11 text-base bg-gray-50 border border-gray-200 rounded-xl px-4 py-2.5 text-gray-900 " \
                    "placeholder:text-gray-400 focus:outline-none focus:ring-2 focus:ring-amber-500/30 " \
                    "focus:border-amber-500 transition-shadow".freeze

  def pos_input_class
    POS_INPUT_CLASS
  end

  # Options for the POS delivery area picker (Order details and the Place order
  # fee popup): the branch's active areas, plus the order's own area even if it
  # was switched off since. Searchable by English and Arabic name; `fee` is what
  # the browser puts into the fee box. Empty when the branch has no areas, and
  # then the picker is not shown at all.
  # The register's cart carries the customer phone popup (pos/_customer_phone_dialog)
  # for a saved pickup or dine-in order with items and no customer, at a branch
  # that has not turned the customer off for that order type.
  def pos_customer_phone_dialog?(order)
    pos_customer_phone_button?(order) && order.persisted? && !order.editing_placed? && order.order_items.any?
  end

  # The F6 button beside the cart chips. The chips sit outside the cart frame and
  # are not re-rendered when items change, so the button shows whenever the order
  # type allows it and simply does nothing until the popup exists (an empty cart).
  def pos_customer_phone_button?(order)
    order.customer_id.nil? && !order.delivery? && order.customer_mode != "off"
  end

  # "50% off" / "20 off" / "Free delivery" while the area's offer runs, else nil.
  def delivery_offer_badge(area)
    return unless area.fee_discount_cents.positive?
    return t("delivery_offer.free") if area.charged_fee_cents.zero?

    value = area.discount_type == "percentage" ? "#{number_with_precision(area.discount_value, strip_insignificant_zeros: true)}%" : number_with_precision(area.discount_value, precision: 2, strip_insignificant_zeros: true)
    t("delivery_offer.amount_off", value: value)
  end

  # Areas with a running offer first, each group in its usual order.
  def delivery_areas_offers_first(areas)
    areas.partition { |area| area.fee_discount_cents.positive? }.flatten
  end

  def pos_delivery_area_options(order)
    areas = (order.location || @pos_location)&.delivery_areas&.active&.ordered.to_a || []
    areas |= [order.delivery_area] if order.delivery_area
    areas.map do |a|
      { value: a.id, label: "#{a.display_name} — #{format_amount(a.charged_fee_cents)}", badge: delivery_offer_badge(a),
        keywords: [a.name, a.name_ar].compact.join(" "),
        fee: format("%.2f", a.charged_fee_cents / 100.0) }
    end
  end

  def pos_btn_primary_class
    "w-full min-h-11 bg-gray-900 hover:bg-gray-800 text-white py-2.5 rounded-xl text-sm font-semibold transition-colors"
  end

  def pos_btn_accent_class
    "w-full min-h-11 bg-amber-600 hover:bg-amber-700 text-white py-2.5 rounded-xl text-sm font-semibold transition-colors"
  end

  def pos_cart_chevron_icon
    tag.svg(
      class: "w-5 h-5 text-stone-500 transition-transform duration-200 group-open:rotate-180",
      fill: "none", stroke: "currentColor", viewBox: "0 0 24 24", "aria-hidden": "true"
    ) do
      tag.path("stroke-linecap": "round", "stroke-linejoin": "round", "stroke-width": "2", d: "M19 9l-7 7-7-7")
    end
  end

  def pos_cart_expansion_summary_class
    "group/expansion flex items-center justify-between gap-2 px-4 py-3 cursor-pointer list-none " \
      "hover:bg-stone-100/70 transition-colors [&::-webkit-details-marker]:hidden"
  end

  # added: the line the cashier just added — amber ring and tint so it is easy to find
  # in the sorted basket.
  def pos_cart_line_item_class(added: false)
    base = "rounded-2xl p-3 shadow-[0_1px_2px_rgba(0,0,0,0.06)] transition-colors"
    added ? "#{base} bg-amber-50 ring-2 ring-amber-400" : "#{base} bg-white ring-1 ring-stone-200/50"
  end

  def pos_cart_qty_minus_btn_class
    "w-9 h-9 inline-flex items-center justify-center rounded-full bg-red-100 hover:bg-red-200 " \
      "active:bg-red-300 text-red-800 text-lg font-semibold leading-none transition-colors ring-1 ring-red-200/80"
  end

  def pos_cart_qty_plus_btn_class
    "w-9 h-9 inline-flex items-center justify-center rounded-full bg-emerald-100 hover:bg-emerald-200 " \
      "active:bg-emerald-300 text-emerald-800 text-lg font-semibold leading-none transition-colors ring-1 ring-emerald-200/80"
  end

  def pos_cart_totals_card_class
    "mx-3 mb-2 rounded-2xl bg-white px-4 py-3 shadow-[0_1px_2px_rgba(0,0,0,0.06)] ring-1 ring-stone-200/50 shrink-0"
  end

  def pos_cart_filled_btn_class
    "w-full min-h-11 bg-stone-900 hover:bg-stone-800 active:bg-stone-950 text-white py-3 rounded-full " \
      "text-sm font-medium transition-colors shadow-sm disabled:opacity-40 disabled:pointer-events-none"
  end

  def pos_cart_outlined_btn_class
    "w-full min-h-11 bg-transparent hover:bg-stone-100 active:bg-stone-200 text-stone-800 " \
      "border border-stone-300 py-3 rounded-full text-sm font-medium transition-colors"
  end

  def pos_cart_tonal_btn_class
    "text-sm font-medium text-stone-700 hover:bg-stone-100 active:bg-stone-200 px-3 py-2 " \
      "rounded-full border border-stone-200 transition-colors shrink-0"
  end

  def pos_cart_text_btn_class
    "text-xs font-medium text-red-700 hover:bg-red-50 active:bg-red-100 px-2.5 py-1.5 rounded-full transition-colors"
  end

  def pos_cart_input_class
    "w-full min-h-10 text-sm bg-white border border-stone-300 rounded-xl px-3 py-2 text-stone-900 " \
      "placeholder:text-stone-400 focus:outline-none focus:ring-2 focus:ring-amber-600/20 " \
      "focus:border-amber-600 transition-shadow"
  end


  def vendor_invoice_payment_badge(status)
    label = t("inventory.vendor_invoices.payment_statuses.#{status}", default: status.to_s.humanize)
    badge_class = case status.to_s
                  when "unpaid" then "bg-amber-100 text-amber-900 border-amber-200"
                  when "partially_paid" then "bg-blue-100 text-blue-900 border-blue-200"
                  when "paid" then "bg-green-100 text-green-800 border-green-200"
                  when "void" then "bg-gray-100 text-gray-700 border-gray-200"
                  else "bg-gray-100 text-gray-700 border-gray-200"
                  end
    [label, badge_class]
  end

  def vendor_invoice_line_unit_price_dollars(line)
    cents = line.unit_price_cents.to_i
    return nil if cents.zero? && line.new_record?

    (cents.to_d / 100).round(2)
  end

  def vendor_invoice_line_line_total_dollars(line)
    cents = line.line_total_cents.to_i
    return nil if cents.zero? && line.new_record?

    (cents.to_d / 100).round(2)
  end

  def vendor_invoice_discount_amount_dollars(invoice)
    return nil unless invoice.discount_type == "fixed_amount"
    return nil if invoice.discount_value.blank?

    (invoice.discount_value.to_i / 100.0).round(2)
  end

  # "Online payment · InstaPay", the invoice's own payment method.
  def customer_invoice_method_label(invoice)
    label = t("sales.customer_invoices.payment_methods.#{invoice.payment_method}")
    invoice.sales_payment_method ? "#{label} · #{invoice.sales_payment_method.name}" : label
  end

  # [[label, cents], …] for an invoice paid partly from the customer's credit:
  # the credit part, then what its method collects. An invoice paid by several
  # methods lists each payment. Empty for any other invoice.
  def customer_invoice_payment_parts(invoice)
    if invoice.split?
      credit = invoice.credit_part_cents
      parts = invoice.invoice_payments.map { |payment| [payment.method_label, payment.amount_cents] }
      parts.unshift([t("sales.customer_invoices.payment_methods.customer_credit"), credit]) if credit.positive?
      return parts
    end
    return [] unless invoice.split_with_credit?

    [[t("sales.customer_invoices.payment_methods.customer_credit"), invoice.credit_part_cents],
     [customer_invoice_method_label(invoice), invoice.collect_cents]]
  end

  # "Discount (10%)" or "Discount" for a fixed amount; the amount is its own column.
  def customer_invoice_discount_label(invoice)
    return t("sales.customer_invoices.discount.title") unless invoice.discount_type == "percentage"

    percent = invoice.discount_percent.to_d
    t("sales.customer_invoices.discount.percentage_label",
      value: percent == percent.truncate ? percent.to_i : percent.to_s("F"))
  end

  def vendor_invoice_discount_label(invoice)
    return nil unless invoice.discounted?

    case invoice.discount_type
    when "percentage"
      t("inventory.vendor_invoices.discount_percentage_label", value: invoice.discount_value)
    when "fixed_amount"
      t("inventory.vendor_invoices.discount_fixed_label", amount: format_money(invoice.discount_cents))
    end
  end

  def ingredient_status_badge(ingredient)
    case ingredient.stock_status
    when :out then [t("inventory.stock_status.out"), "bg-red-100 text-red-800 border border-red-200"]
    when :low then [t("inventory.stock_status.low"), "bg-red-100 text-red-800 border border-red-200"]
    when :near then [t("inventory.stock_status.near"), "bg-amber-100 text-amber-900 border border-amber-200"]
    else [t("inventory.stock_status.ok"), "bg-green-100 text-green-800 border border-green-200"]
    end
  end

  # Grey "Inactive" chip beside an ingredient's name; nothing when it is active.
  def inactive_ingredient_chip(ingredient, css: "ms-2")
    return if ingredient.active?

    tag.span(t("inventory.inactive_badge"),
             class: "#{css} inline-flex align-middle rounded-full bg-gray-200 px-2 py-0.5 text-[11px] font-semibold text-gray-700",
             data: { inactive_ingredient: ingredient.id })
  end

  def inventory_adjustment_type_label(type)
    t("inventory.adjustment_types.#{type}", default: type.to_s.humanize)
  end

  def order_type_class(order_type)
    case order_type
    when "delivery" then "bg-blue-100 text-blue-800"
    when "table" then "bg-purple-100 text-purple-800"
    else "bg-amber-100 text-amber-800"
    end
  end

  def order_type_border_class(order_type)
    case order_type
    when "delivery" then "border-blue-200"
    when "table" then "border-purple-200"
    else "border-amber-200"
    end
  end

  def user_role_class(role)
    case role
    when "owner" then "bg-purple-100 text-purple-800"
    when "manager" then "bg-blue-100 text-blue-800"
    when "accountant" then "bg-teal-100 text-teal-800"
    when "cashier" then "bg-green-100 text-green-800"
    when "kitchen" then "bg-orange-100 text-orange-800"
    else "bg-gray-100 text-gray-700"
    end
  end

  def stock_take_status_class(status)
    case status
    when "completed" then "bg-green-100 text-green-800"
    when "in_progress" then "bg-amber-100 text-amber-900"
    when "completing" then "bg-blue-100 text-blue-900"
    when "failed" then "bg-red-100 text-red-800"
    when "cancelled" then "bg-gray-100 text-gray-700"
    else "bg-gray-100 text-gray-700"
    end
  end

  def stock_take_status_label(status)
    t("inventory.stock_takes.statuses.#{status}", default: status.to_s.humanize)
  end

  def stock_take_status_border_class(status)
    case status
    when "completed" then "border-green-200"
    when "in_progress" then "border-amber-200"
    when "completing" then "border-blue-200"
    when "failed" then "border-red-200"
    else "border-gray-200"
    end
  end

  def stock_transfer_status_badge(status)
    label = t("inventory.stock_transfers.statuses.#{status}", default: status.to_s.humanize)
    badge_class = case status.to_s
                  # Dashed border reads as "not final yet".
                  when "draft" then "bg-white text-gray-500 border-gray-300 border-dashed"
                  when "requested" then "bg-amber-100 text-amber-900 border-amber-200"
                  when "awaiting_receipt" then "bg-blue-100 text-blue-900 border-blue-200"
                  when "partially_received" then "bg-violet-100 text-violet-900 border-violet-200"
                  when "completed" then "bg-green-100 text-green-800 border-green-200"
                  when "cancelled" then "bg-gray-100 text-gray-700 border-gray-200"
                  # legacy
                  when "sent" then "bg-blue-100 text-blue-900 border-blue-200"
                  when "received" then "bg-green-100 text-green-800 border-green-200"
                  else "bg-gray-100 text-gray-700 border-gray-200"
                  end
    [label, badge_class]
  end

  def stock_transfer_shipment_status_badge(status)
    label = t("inventory.stock_transfers.shipment_statuses.#{status}", default: status.to_s.humanize)
    badge_class = case status.to_s
                  when "in_transit" then "bg-blue-100 text-blue-900 border-blue-200"
                  when "received" then "bg-green-100 text-green-800 border-green-200"
                  when "voided" then "bg-red-50 text-red-800 border-red-200"
                  # Distinct from voided: stock really moved and was moved back,
                  # which is a different thing from a load that never left.
                  when "reverted" then "bg-purple-50 text-purple-800 border-purple-200"
                  else "bg-gray-100 text-gray-700 border-gray-200"
                  end
    [label, badge_class]
  end

  def monthly_payroll_sort_link(label, column, sort:, direction:, payroll_month:)
    next_direction = sort == column && direction == "asc" ? "desc" : "asc"
    link_class = "inline-flex items-center gap-1 hover:text-gray-900 transition-colors"
    link_class += sort == column ? " text-gray-900" : " text-gray-500"

    link_to admin_accounting_monthly_payroll_path(
              request.query_parameters.merge(
                payroll_month: payroll_month.strftime("%Y-%m"),
                sort: column,
                direction: next_direction
              )
            ),
            class: link_class do
      safe_join([label, payroll_sort_indicator(sort, direction, column)])
    end
  end

  def staff_index_sort_link(label, column, sort:, direction:)
    next_direction = sort == column && direction == "asc" ? "desc" : "asc"
    link_class = "inline-flex items-center gap-1 hover:text-gray-900 transition-colors"
    link_class += sort == column ? " text-gray-900" : " text-gray-500"

    link_to admin_users_path(request.query_parameters.merge(sort: column, direction: next_direction)),
            class: link_class do
      safe_join([label, payroll_sort_indicator(sort, direction, column)])
    end
  end

  # Literal class strings (not interpolated) so Tailwind's purge keeps them.
  ATTENDANCE_COLOR_CLASSES = {
    "emerald" => "bg-emerald-100 text-emerald-800",
    "teal"    => "bg-teal-100 text-teal-800",
    "blue"    => "bg-blue-100 text-blue-800",
    "indigo"  => "bg-indigo-100 text-indigo-800",
    "amber"   => "bg-amber-100 text-amber-800",
    "red"     => "bg-red-100 text-red-800",
    "gray"    => "bg-gray-100 text-gray-700"
  }.freeze

  def attendance_color_classes(color)
    ATTENDANCE_COLOR_CLASSES[color.to_s] || ATTENDANCE_COLOR_CLASSES["gray"]
  end

  # status.label is the raw string stored on the row (seeded in English). Translate
  # it for the known seeded codes; a company-renamed or future custom status falls
  # back to whatever was typed in, since that text can't be machine-translated.
  def attendance_status_label(status)
    return "" if status.nil?

    t("accounting.attendance_statuses.#{status.code}", default: status.label)
  end

  # A status's letter code in its grid color, plus its label — e.g. for the
  # attendance change-history popover, so "P → A" reads the same letters the
  # grid itself uses, not just the long label.
  def attendance_status_chip(status)
    return tag.span(t("accounting.shared.em_dash"), class: "text-gray-400") if status.nil?

    tag.span(class: "inline-flex items-center gap-1.5") do
      concat tag.span(status.symbol, class: "inline-flex items-center justify-center w-5 h-5 rounded text-[10px] font-bold shrink-0 #{attendance_color_classes(status.color)}")
      concat attendance_status_label(status)
    end
  end

  def admin_nav_link_class(active = false)
    base = "flex items-center gap-3 py-2.5 px-2 rounded-lg hover:bg-gray-700 whitespace-nowrap"
    active ? "#{base} bg-gray-700" : base
  end

  # Simple, self-authored line icons for the admin sidebar. Kept intentionally
  # geometric so they render crisply at 20px and can't break like copy-pasted
  # long icon paths. Inherit color/size from the parent link.
  ADMIN_NAV_ICON_PATHS = {
    dashboard: '<rect x="3" y="3" width="7" height="7" rx="1"/><rect x="14" y="3" width="7" height="7" rx="1"/><rect x="3" y="14" width="7" height="7" rx="1"/><rect x="14" y="14" width="7" height="7" rx="1"/>',
    orders: '<path d="M6 3h9l4 4v13a1 1 0 0 1-1 1H6a1 1 0 0 1-1-1V4a1 1 0 0 1 1-1z"/><path d="M14 3v4h4"/><path d="M8 12h8M8 16h5"/>',
    menu: '<path d="M4 5a2 2 0 0 1 2-2h5v16H6a2 2 0 0 0-2 2V5z"/><path d="M20 5a2 2 0 0 0-2-2h-5v16h5a2 2 0 0 1 2 2V5z"/>',
    customers: '<circle cx="8.5" cy="8" r="3"/><circle cx="16" cy="9" r="2.3"/><path d="M3 20a5.5 5.5 0 0 1 11 0"/><path d="M15 14.6a5 5 0 0 1 6 5.4"/>',
    inventory: '<path d="M12 3l8 4.5v9L12 21l-8-4.5v-9L12 3z"/><path d="M4 7.5l8 4.5 8-4.5"/><path d="M12 12v9"/>',
    accounting: '<rect x="5" y="3" width="14" height="18" rx="2"/><rect x="8" y="6" width="8" height="3" rx="0.5"/><path d="M8.5 13h0M12 13h0M15.5 13h0M8.5 16.5h0M12 16.5h0M15.5 16.5h0"/>',
    settings: '<path d="M4 6h8M16 6h4"/><circle cx="14" cy="6" r="2"/><path d="M4 12h4M12 12h8"/><circle cx="10" cy="12" r="2"/><path d="M4 18h8M16 18h4"/><circle cx="14" cy="18" r="2"/>',
    pos: '<rect x="3" y="4" width="18" height="12" rx="2"/><path d="M8 20h8M12 16v4"/>',
    kitchen: '<path d="M4 9h16"/><path d="M6 9v7a3 3 0 0 0 3 3h6a3 3 0 0 0 3-3V9"/><path d="M2 12h2M20 12h2"/><path d="M11 5c-.5.7-.5 1.3 0 2M14 5c-.5.7-.5 1.3 0 2"/>',
    production: '<path d="M3 21h18"/><path d="M5 21V11l5 3V11l5 3V8l4 2v11"/><path d="M8 21v-3M12 21v-3M16 21v-3"/>',
    ledgers: '<path d="M5 4h13a1 1 0 0 1 1 1v15a1 1 0 0 1-1 1H7a2 2 0 0 1-2-2V4z"/><path d="M5 18.5A1.5 1.5 0 0 1 6.5 17H19"/><path d="M9 8h6M9 11h4"/>',
    transactions: '<path d="M7 5v12M7 5L4 8M7 5l3 3"/><path d="M17 19V7M17 19l3-3M17 19l-3-3"/>',
    reports: '<path d="M4 20h16"/><rect x="6" y="12" width="3" height="5"/><rect x="10.5" y="8" width="3" height="9"/><rect x="15" y="14" width="3" height="3"/>',
    gear: '<path d="M10.343 3.94c.09-.542.56-.94 1.11-.94h1.093c.55 0 1.02.398 1.11.94l.149.894c.07.424.384.764.78.93.398.164.855.142 1.205-.108l.737-.527a1.125 1.125 0 0 1 1.45.12l.773.774c.39.389.44 1.002.12 1.45l-.527.737c-.25.35-.272.806-.107 1.204.165.397.505.71.93.78l.893.15c.543.09.94.56.94 1.11v1.093c0 .55-.397 1.02-.94 1.11l-.893.149c-.425.07-.765.383-.93.78-.165.398-.143.854.107 1.204l.527.738c.32.447.269 1.06-.12 1.45l-.774.773a1.125 1.125 0 0 1-1.449.12l-.738-.527c-.35-.25-.806-.272-1.203-.107-.397.165-.71.505-.781.929l-.149.894c-.09.542-.56.94-1.11.94h-1.094c-.55 0-1.019-.398-1.11-.94l-.148-.894c-.071-.424-.384-.764-.781-.93-.398-.164-.854-.142-1.204.108l-.738.527c-.447.32-1.06.269-1.45-.12l-.773-.774a1.125 1.125 0 0 1-.12-1.45l.527-.737c.25-.35.273-.806.108-1.204-.165-.397-.505-.71-.93-.78l-.894-.15c-.542-.09-.94-.56-.94-1.11v-1.094c0-.55.398-1.019.94-1.11l.894-.148c.424-.071.765-.384.93-.781.165-.398.143-.854-.108-1.204l-.526-.738a1.125 1.125 0 0 1 .12-1.45l.773-.773a1.125 1.125 0 0 1 1.45-.12l.737.527c.35.25.807.272 1.204.107.397-.165.71-.505.78-.929l.15-.894z"/><path d="M15 12a3 3 0 1 1-6 0 3 3 0 0 1 6 0z"/>',
    operations: '<rect x="6" y="4" width="12" height="17" rx="2"/><path d="M9 4V3.5A.5.5 0 0 1 9.5 3h5a.5.5 0 0 1 .5.5V4"/><path d="M9 10h6M9 13.5h6M9 17h4"/>',
    search: '<circle cx="11" cy="11" r="7"/><path d="M21 21l-4.3-4.3"/>',
    website: '<circle cx="12" cy="12" r="9"/><path d="M3 12h18"/><path d="M12 3a14 14 0 0 1 0 18M12 3a14 14 0 0 0 0 18"/>',
    tickets: '<path d="M4 7a2 2 0 0 1 2-2h12a2 2 0 0 1 2 2v2a2 2 0 0 0 0 4v2a2 2 0 0 1-2 2H6a2 2 0 0 1-2-2v-2a2 2 0 0 0 0-4V7z"/><path d="M14 5v12" stroke-dasharray="2 2"/>'
  }.freeze

  def admin_nav_icon(name, css: "w-5 h-5 shrink-0")
    inner = ADMIN_NAV_ICON_PATHS[name.to_sym]
    return "".html_safe if inner.nil?

    content_tag(:svg, raw(inner),
      class: css, viewBox: "0 0 24 24", fill: "none",
      stroke: "currentColor", "stroke-width": "1.7",
      "stroke-linecap": "round", "stroke-linejoin": "round",
      "aria-hidden": "true")
  end

  def admin_nav_active?(*prefixes)
    prefixes.any? { |prefix| controller_path == prefix || controller_path.start_with?("#{prefix}/") }
  end

  # Controllers surfaced under the Settings section (some live in other
  # namespaces but are presented as Settings tabs).
  SETTINGS_SECTION_CONTROLLERS = %w[
    admin/settings admin/users admin/locations admin/printers admin/workstations admin/roles
    admin/accounting/integrations admin/accounting/payment_method_treasuries
    admin/ticket_categories admin/sales/price_tiers admin/sales/payment_methods admin/sales/stage_accesses
  ].freeze

  def in_settings_section?
    admin_nav_active?(*SETTINGS_SECTION_CONTROLLERS)
  end

  # ── Permission-driven accounting nav ─────────────────────────────
  # Only tabs the user can? see are rendered; group/section links land on the
  # first accessible tab, so clicking never 403s.
  # A tab is shown only when the user has the permission AND the module it belongs
  # to is enabled for this company's business profile (tabs with no :feature are
  # always feature-enabled).
  def tab_feature_enabled?(tab)
    feature = tab[:feature]
    feature.nil? || Current.company&.feature_enabled?(feature)
  end

  def accounting_visible_tabs(group)
    group[:tabs].select { |tab| tab_feature_enabled?(tab) && current_user.can?(tab[:permission]) }
  end

  def accounting_visible_groups
    AccountingNav::GROUPS.select { |group| accounting_visible_tabs(group).any? }
  end

  def accounting_sidebar_groups
    accounting_visible_groups.map { |group| group.merge(tabs: accounting_visible_tabs(group)) }
  end

  # Sidebar list: every non-report tab, flattened — Ledgers, Transactions and
  # Setup no longer get their own sub-headers now that Reports has its own
  # dedicated hub page. The dashboard tab lives in the :reports group and
  # moves to the hub with the rest of them.
  def accounting_sidebar_items
    accounting_sidebar_groups.reject { |g| g[:key] == :reports }.flat_map { |g| g[:tabs] }
  end

  def accounting_report_items
    group = accounting_sidebar_groups.find { |g| g[:key] == :reports }
    group ? group[:tabs] : []
  end

  def accounting_any_access?
    accounting_sidebar_items.any?
  end

  def accounting_tab_active?(tab)
    return false unless controller.controller_name == tab[:controller]

    tab[:action].nil? || params[:action] == tab[:action]
  end

  # ── Permission-driven inventory nav ──────────────────────────────
  def inventory_visible_tabs(group)
    group[:tabs].select do |tab|
      tab_feature_enabled?(tab) && Array(tab[:permission]).all? { |key| current_user.can?(key) }
    end
  end

  def inventory_visible_groups
    InventoryNav::GROUPS.select { |group| inventory_visible_tabs(group).any? }
  end

  def inventory_sidebar_groups
    inventory_visible_groups.map { |group| group.merge(tabs: inventory_visible_tabs(group)) }
  end

  # Sidebar list: every non-report tab, flattened — Operations and Setup no
  # longer get their own sub-headers now that Reports has its own dedicated
  # hub page.
  def inventory_sidebar_items
    inventory_sidebar_groups.reject { |g| g[:key] == :reports }.flat_map { |g| g[:tabs] }
  end

  def inventory_report_items
    group = inventory_sidebar_groups.find { |g| g[:key] == :reports }
    group ? group[:tabs] : []
  end

  def inventory_any_access?
    inventory_sidebar_items.any?
  end

  def inventory_tab_active?(tab)
    return false unless controller.controller_path.start_with?("admin/inventory")

    inventory_tab_matches?(tab)
  end

  def inventory_tab_matches?(tab)
    names = Array(tab[:controllers].presence || tab[:controller])
    return false unless names.include?(controller.controller_name)

    tab[:action].nil? || params[:action] == tab[:action]
  end

  # ── Menu nav (restaurant) ──────────────────────────────────────────
  # The Menu section's pages, listed in the sidebar like Inventory and Sales.
  # One permission (menu:manage) gates the whole section; the caller checks it.
  MENU_SIDEBAR_ITEMS = [
    { controllers: %w[menu_items combination_recipes], label: "admin.menu_nav.menu_items", path: :admin_menu_items_path },
    { controllers: %w[categories], label: "admin.menu_nav.categories", path: :admin_categories_path },
    { controllers: %w[modifier_groups modifiers], label: "admin.menu_nav.modifier_groups", path: :admin_modifier_groups_path },
    { controllers: %w[combos], label: "admin.menu_nav.combos", path: :admin_combos_path },
    { controllers: %w[menu_promos], label: "admin.menu_nav.menu_promos", path: :admin_menu_promos_path },
    { controllers: %w[cheapest_free_offers], label: "admin.menu_nav.cheapest_free_offers", path: :admin_cheapest_free_offers_path },
    { controllers: %w[upsell_rules], label: "admin.menu_nav.upsell_rules", path: :admin_upsell_rules_path }
  ].freeze

  def menu_sidebar_items
    MENU_SIDEBAR_ITEMS
  end

  def menu_section_active?
    admin_nav_active?("admin/menu_items", "admin/categories", "admin/combos", "admin/menu_promos", "admin/cheapest_free_offers", "admin/upsell_rules",
      "admin/modifiers", "admin/modifier_groups", "admin/tax_rates")
  end

  def menu_tab_active?(tab)
    menu_section_active? && tab[:controllers].include?(controller.controller_name)
  end

  # ── Permission-driven sales nav ───────────────────────────────────
  # Sales lists only the day-to-day selling work, in funnel order. The public
  # website has its own module (website_sidebar_items), set-once setup lives in
  # Settings (sales_settings_items) and Tickets is its own link next to
  # Customers (tickets_nav_visible?). Sales reports, Leads reports and the
  # customer statements (balances) list are reachable only from the Reports
  # hub (see sales_report_items below).
  def sales_sidebar_items
    items = []
    credit_sales = Current.company&.feature_enabled?(:ar_credit_sales)
    manages_customers = current_user.can?("customers:manage")

    if Current.company&.feature_enabled?(:leads) && current_user.can?("leads:view")
      items << { controller: "leads", label: "sales.nav.leads", path: :admin_sales_leads_path }
    end

    if ::Sales::OwnershipScope.applies_to?(Current.company) &&
       current_user.can?(::Admin::Sales::ActivitiesController::PERMISSION)
      items << { controller: "activities", label: "sales.nav.activities", path: :admin_sales_activities_path }
    end

    if credit_sales && manages_customers
      items << { controller: "customer_invoices", label: "sales.nav.invoices", path: :admin_sales_customer_invoices_path }
    end

    if credit_sales && manages_customers && Current.company&.feature_enabled?(:storefront) &&
       ::StorefrontOrders.reviewer?(current_user)
      items << { controller: "storefront_order_requests", label: "sales.nav.web_orders", path: :admin_sales_storefront_order_requests_path }
    end

    if credit_sales && manages_customers
      items << { controller: "credit_notes", label: "sales.nav.credit_notes", path: :admin_sales_credit_notes_path }
      items << { controller: "shipping_companies", label: "sales.nav.shipping_companies", path: :admin_sales_shipping_companies_path }
    end

    if credit_sales && manages_customers && current_user.can?("sales:manage_bundles")
      items << { controller: "bundles", label: "sales.nav.bundles", path: :admin_sales_bundles_path }
    end

    items
  end

  def sales_any_access?
    sales_sidebar_items.any?
  end

  # Sales controllers that show under another sidebar entry, so the Sales
  # module doesn't also light up for them.
  SALES_ELSEWHERE_CONTROLLERS = %w[
    admin/sales/storefronts admin/sales/storefront_listings admin/sales/storefront_categories
    admin/sales/storefront_sections admin/sales/storefront_pages
    admin/sales/price_tiers admin/sales/payment_methods admin/sales/stage_accesses
    admin/sales/tickets admin/sales/ticket_comments
    admin/sales/customer_statements
  ].freeze

  def sales_section_active?
    admin_nav_active?("admin/sales") && !admin_nav_active?(*SALES_ELSEWHERE_CONTROLLERS) && !report_page?
  end

  def sales_tab_active?(tab)
    return false unless controller.controller_path.start_with?("admin/sales")

    controller.controller_name == tab[:controller]
  end

  # ── Website nav (storefront) ──────────────────────────────────────
  # The public website is its own job, so it gets its own module.
  WEBSITE_SIDEBAR_ITEMS = [
    { controller: "storefront_listings", label: "nav.website_items.products", path: :admin_sales_storefront_listings_path },
    { controller: "storefront_categories", label: "nav.website_items.categories", path: :admin_sales_storefront_categories_path },
    { controller: "storefront_sections", label: "nav.website_items.home_page", path: :admin_sales_storefront_sections_path },
    { controller: "storefront_pages", label: "nav.website_items.pages", path: :admin_sales_storefront_pages_path },
    { controller: "storefronts", label: "nav.website_items.settings", path: :admin_sales_storefront_path }
  ].freeze

  def website_sidebar_items
    return [] unless Current.company&.feature_enabled?(:storefront) && current_user.can?("storefront:manage")

    WEBSITE_SIDEBAR_ITEMS
  end

  def website_section_active?
    admin_nav_active?(*WEBSITE_SIDEBAR_ITEMS.map { |item| "admin/sales/#{item[:controller]}" })
  end

  # ── Tickets (distribution customer service) ───────────────────────
  # The Reports link stays lit on the hub's pages that live under Sales.
  # Report pages belong to the Reports row, not to the module whose URL they
  # live under: /admin/inventory/reports/stock_levels lights Reports and leaves
  # Inventory collapsed. A page counts when its controller is listed on the
  # Reports hub (the :reports groups of both navs, plus the sales and staff
  # reports the hub adds).
  REPORT_PAGE_CONTROLLERS = (
    AccountingNav::GROUPS.find { |g| g[:key] == :reports }[:tabs].map { |t| "admin/accounting/#{t[:controller]}" } +
    InventoryNav::GROUPS.find { |g| g[:key] == :reports }[:tabs].map { |t| "admin/inventory/#{t[:controller]}" } +
    %w[
      admin/accounting/staff_payments_reports admin/accounting/staff_debts_reports admin/accounting/shortage_moves_reports
      admin/sales/reports admin/sales/lead_reports admin/sales/customer_statements admin/sales/customer_insights
    ]
  ).uniq.freeze

  def report_page?
    REPORT_PAGE_CONTROLLERS.include?(controller_path)
  end

  def reports_section_active?
    admin_nav_active?("admin/reports") || report_page?
  end

  def tickets_nav_visible?
    ::Sales::OwnershipScope.applies_to?(Current.company) && ::Ticket.worker?(current_user)
  end

  def tickets_section_active?
    admin_nav_active?("admin/sales/tickets", "admin/sales/ticket_comments")
  end

  # Sales setup that is set once and rarely touched — listed in Settings under
  # a "Sales" heading. Same permissions as when it lived in the Sales list.
  def sales_settings_items
    return [] unless Current.company&.feature_enabled?(:ar_credit_sales) && current_user.can?("customers:manage")

    items = [
      { label: t("sales.nav.price_tiers"), path: admin_sales_price_tiers_path, controller: "price_tiers" },
      { label: t("sales.nav.payment_methods"), path: admin_sales_payment_methods_path, controller: "payment_methods" }
    ]
    if current_user.owner?
      items << { label: t("sales.nav.stage_accesses"), path: admin_sales_stage_access_path, controller: "stage_accesses" }
    end
    items
  end

  # ── Reports hub — one page for every report across modules ───────
  # Inventory/Accounting expose their own report tabs (see *_report_items
  # above, sourced from the same Nav modules the sidebar uses); Sales
  # (distribution) only has these pages, defined inline here since it isn't
  # modeled as a Nav module like the other two. Each entry is gated on its own
  # feature+permission — ar_credit_sales and leads are independent (a company
  # can have a lead pipeline without full AR credit sales), so this builds the
  # list item-by-item rather than all-or-nothing.
  def sales_report_items
    items = []
    # Sales reps (limited to their own clients) reach no sales report at all;
    # they see their at-risk clients under Customers instead.
    return items unless sales_reports_allowed?

    return items unless report_permitted?(:admin_sales_reports_path)

    if Current.company&.feature_enabled?(:ar_credit_sales)
      items << { label: t("sales.reports.title"), path: :admin_sales_reports_path, description: t("sales.reports.description") }
      items << { label: t("sales.statements.title"), path: :admin_sales_customer_statements_path,
                 description: t("sales.statements.description") }
      items << { label: t("sales.customer_insights.title"), path: :admin_sales_customer_insights_path,
                 description: t("sales.customer_insights.description") }
    end

    if Current.company&.feature_enabled?(:leads)
      items << { label: t("sales.nav.lead_reports"), path: :admin_sales_lead_reports_path,
                 description: t("sales.lead_reports.description") }
    end

    items
  end

  # False for a sales rep: someone limited to their own clients
  # (Sales::OwnershipScope#limited?). The four sales reports refuse them —
  # see SalesReportsAccess.
  def sales_reports_allowed?
    !::Sales::OwnershipScope.for(current_user).limited?
  end

  # Customers becomes a sub-menu (All customers / At risk) where the
  # distribution sales area exists; restaurants keep the single link.
  def customers_at_risk_access?
    current_user.can?("customers:manage") && Current.company&.feature_enabled?(:ar_credit_sales)
  end

  CUSTOMERS_SIDEBAR_ITEMS = [
    { label: "nav.customers_menu.all", path: :admin_customers_path, controller: "admin/customers" },
    { label: "nav.customers_menu.at_risk", path: :admin_customers_at_risk_path, controller: "admin/customers/at_risk" }
  ].freeze

  def customers_sidebar_items = CUSTOMERS_SIDEBAR_ITEMS

  # The merge screen and the Merged tab belong to "All customers".
  def customers_sidebar_item_active?(item)
    return true if controller_path == item[:controller]

    item[:controller] == "admin/customers" && controller_path.in?(%w[admin/customers/merges admin/customers/merged])
  end

  def reports_hub_items
    inventory = inventory_report_items.map { |tab| { label: bt_t(tab[:label]), path: tab[:path], description: t(tab[:description]) } }
    accounting = accounting_report_items.map { |tab| { label: t(tab[:label]), path: tab[:path], description: t(tab[:description]) } }

    inventory + accounting + sales_report_items + staff_report_items
  end

  # The reports this user can open, arranged by ReportsHub::GROUPS. Groups with
  # nothing to show are left out.
  def reports_hub_sections
    items = reports_hub_items.index_by { |item| item[:path] }

    ReportsHub::GROUPS.filter_map do |key, paths|
      group = items.values_at(*paths).compact
      next if group.empty?

      { key: key, label: t("reports_hub.groups.#{key}"),
        items: group.map { |item| item.merge(path: public_send(item[:path])) } }
    end
  end

  # Reports about staff and the money that goes to them.
  def staff_report_items
    return [] unless report_permitted?(:admin_accounting_staff_payments_reports_path)

    [{ label: t("accounting.staff_payments_report.title"),
       path: :admin_accounting_staff_payments_reports_path,
       description: t("accounting.staff_payments_report.description") },
     { label: t("accounting.staff_debts_report.title"),
       path: :admin_accounting_staff_debts_reports_path,
       description: t("accounting.staff_debts_report.description") },
     { label: t("accounting.shortage_moves_report.title"),
       path: :admin_accounting_shortage_moves_reports_path,
       description: t("accounting.shortage_moves_report.description") }]
  end

  # Whether this user's role opens the hub report at this path helper
  # (its Reports page group, ReportsHub). Feature switches are checked apart.
  def report_permitted?(path_name)
    current_user.can?(ReportsHub.permission_for_path(path_name))
  end

  def reports_any_access?
    reports_hub_items.any?
  end

  # ── Settings nav — flat, no natural sub-groups ───────────────────
  # Single source of truth for both the sidebar accordion and the command
  # palette; mirrors the exact visibility rules the old in-page settings nav
  # used (role-based, not permission-key based, unlike Inventory/Accounting).
  def settings_nav_items
    items = []
    if current_user.owner? || current_user.accountant?
      items << { label: t("settings.nav.general"), path: admin_settings_path, controller: "settings" }
      items << { label: t("nav.staff"), path: admin_users_path, controller: "users" }
    end
    if current_user.can_access_admin?
      items << { label: t("nav.locations"), path: admin_locations_path, controller: "locations" }
      items << { label: t("nav.printers"), path: admin_printers_path, controller: "printers" }
      items << { label: t("nav.print_jobs"), path: admin_print_logs_path, controller: "print_logs" }
      items << { label: t("nav.workstations"), path: admin_workstations_path, controller: "workstations" }
    end
    if current_user.owner?
      items << { label: t("settings.nav.roles"), path: admin_roles_path, controller: "roles" }
      items << { label: t("settings.nav.integrations"), path: admin_accounting_integrations_path, controller: "integrations" }
      items << { label: t("settings.nav.online_payments"), path: admin_accounting_payment_method_treasuries_path, controller: "payment_method_treasuries" }
    end
    if ::Sales::OwnershipScope.applies_to?(Current.company) && ::Ticket.manager?(current_user)
      items << { label: t("settings.nav.ticket_categories"), path: admin_ticket_categories_path, controller: "ticket_categories" }
    end
    sales_setup = sales_settings_items
    if sales_setup.any?
      items << { heading: t("nav.sales") }
      items.concat(sales_setup)
    end
    items
  end

  # Settings entries that are pages (not the sub-headings between them).
  def settings_nav_links
    settings_nav_items.reject { |item| item[:heading] }
  end

  def settings_nav_item_active?(item)
    controller.controller_name == item[:controller]
  end

  def settings_any_access?
    settings_nav_links.any?
  end

  # ── Command palette (Cmd/Ctrl+K) ─────────────────────────────────
  # Flat, permission-gated list of every destination the sidebar can reach,
  # regardless of how many accordion levels it sits behind — lets a user jump
  # straight to "Ingredients" without expanding Inventory then its Setup group.
  def command_palette_items
    items = []

    if current_user.can?("dashboard:view")
      items << { label: t("nav.dashboard"), path: admin_root_path, group: t("nav.dashboard") }
    end

    menu_selling = tab_feature_enabled?(feature: :menu)
    if menu_selling && current_user.can?("orders:view")
      items << { label: t("nav.orders"), path: admin_orders_path, group: t("nav.groups.sell_serve") }
      items << { label: t("nav.online_orders_admin"), path: admin_online_order_requests_path, group: t("nav.groups.sell_serve") }
    end
    if menu_selling && current_user.can?("menu:manage")
      items << { label: t("nav.menu"), path: admin_menu_items_path, group: t("nav.groups.sell_serve") }
    end
    if current_user.can?("customers:manage")
      items << { label: t("nav.customers"), path: admin_customers_path, group: t("nav.groups.sell_serve") }
    end
    if customers_at_risk_access?
      items << { label: t("customers.at_risk.title"), path: admin_customers_at_risk_path, group: t("nav.customers") }
    end

    if tickets_nav_visible?
      items << { label: t("sales.nav.tickets"), path: admin_sales_tickets_path, group: t("nav.groups.sell_serve") }
    end

    sales_sidebar_items.each do |tab|
      items << { label: t(tab[:label]), path: public_send(tab[:path]), group: t("nav.sales") }
    end

    website_sidebar_items.each do |tab|
      items << { label: t(tab[:label]), path: public_send(tab[:path]), group: t("nav.website") }
    end

    if reports_any_access?
      items << { label: t("nav.reports"), path: admin_reports_path, group: t("nav.reports") }
    end

    inventory_sidebar_groups.reject { |g| g[:key] == :reports }.each do |group|
      group[:tabs].each do |tab|
        items << { label: bt_t(tab[:label]), path: public_send(tab[:path]), group: "#{t('nav.inventory')} · #{t(group[:label])}" }
      end
    end

    accounting_sidebar_groups.reject { |g| g[:key] == :reports }.each do |group|
      group[:tabs].each do |tab|
        items << { label: t(tab[:label]), path: public_send(tab[:path]), group: "#{t('nav.accounting')} · #{t(group[:label])}" }
      end
    end

    # Every report, under the same names and groups as the Reports page.
    reports_hub_sections.each do |section|
      section[:items].each do |item|
        items << { label: item[:label], path: item[:path], group: "#{t('nav.reports')} · #{section[:label]}" }
      end
    end

    settings_nav_links.each do |item|
      items << { label: item[:label], path: item[:path], group: t("nav.settings") }
    end

    if Current.company.restaurant?
      items << { label: t("nav.pos"), path: pos_path, group: t("nav.groups.launch") } if current_user.can?("pos:access")
      items << { label: t("nav.kitchen"), path: kitchen_path, group: t("nav.groups.launch") } if current_user.can?("kitchen:access")
      items << { label: t("nav.production"), path: production_path, group: t("nav.groups.launch") } if current_user.can?("production:access")
    end

    items
  end

  def permission_label(key)
    fallback = key.to_s.split(":").map { |part| part.tr("_", " ").humanize }.join(" · ")
    t("permissions.keys.#{key.to_s.tr(':', '.')}", default: fallback)
  end

  def permission_group_label(group)
    t("permissions.groups.#{group}", default: group.to_s.humanize)
  end

  def treasury_index_sort_link(label, column, sort:, direction:)
    next_direction = sort == column && direction == "asc" ? "desc" : "asc"
    link_class = "inline-flex items-center gap-1 hover:text-gray-900 transition-colors"
    link_class += sort == column ? " text-gray-900" : " text-gray-500"

    link_to admin_accounting_treasuries_path(request.query_parameters.merge(sort: column, direction: next_direction)),
            class: link_class do
      safe_join([label, payroll_sort_indicator(sort, direction, column)])
    end
  end

  def user_active_status_class(active)
    active ? "bg-green-100 text-green-800 border-green-200" : "bg-gray-100 text-gray-600 border-gray-200"
  end

  def payroll_adjustment_sort_link(label, column, user:, payroll_month:, payroll_sort:, payroll_direction:, sortable: true)
    return label unless sortable

    next_direction = payroll_sort == column && payroll_direction == "desc" ? "asc" : "desc"
    link_class = "inline-flex items-center gap-1 hover:text-gray-900 transition-colors"
    link_class += payroll_sort == column ? " text-gray-900" : " text-gray-500"

    link_to admin_user_path(
              user,
              payroll_month: payroll_month,
              payroll_sort: column,
              payroll_direction: next_direction
            ),
            class: link_class do
      safe_join([label, payroll_sort_indicator(payroll_sort, payroll_direction, column)].compact)
    end
  end

  def payroll_sort_indicator(current_sort, current_direction, column)
    return unless current_sort == column

    tag.span(current_direction == "asc" ? "↑" : "↓", class: "text-amber-700 not-italic", aria: { hidden: true })
  end

  def payroll_show_url_params(month)
    {
      payroll_month: month,
      payroll_sort: params[:payroll_sort].presence,
      payroll_direction: params[:payroll_direction].presence
    }.compact
  end

  # e.g. "15d +1 −0.5" — matches monthly payroll attendance breakdown.
  def payroll_attendance_days_label(summary)
    return unless summary&.attendance_recorded

    label = +"#{number_with_precision(summary.payable_days, precision: 2, strip_insignificant_zeros: true)}"
    label << t("accounting.monthly_payroll.days_short")
    if summary.bonus_days.to_d.positive?
      label << " #{with_sign("+", number_with_precision(summary.bonus_days, precision: 2, strip_insignificant_zeros: true))}"
    end
    if summary.penalty_days.to_d.positive?
      label << " #{with_sign("−", number_with_precision(summary.penalty_days, precision: 2, strip_insignificant_zeros: true))}"
    end
    label
  end

  # Short chip text for a monthly payroll review flag (Accounting::PayrollReviewFlags).
  def payroll_review_flag_label(flag)
    case flag.key
    when :big_change
      sign = flag.args[:percent].positive? ? "+" : "−"
      t("accounting.monthly_payroll.review.big_change",
        percent: "#{sign}#{flag.args[:percent].abs}",
        month: l(flag.args[:previous_month], format: "%B"))
    else
      t("accounting.monthly_payroll.review.#{flag.key}")
    end
  end

  # Background for a payroll cell that one of the row's flags is about:
  # red if any matching flag is red, amber otherwise, nothing if none match.
  def payroll_review_cell_class(flags, *keys)
    matching = flags.select { |f| keys.include?(f.key) }
    return "" if matching.empty?

    matching.any?(&:red?) ? "bg-red-50" : "bg-amber-50"
  end

  # Tooltip for the chip: the numbers behind the flag.
  def payroll_review_flag_detail(flag)
    case flag.key
    when :zero_pay
      t("accounting.monthly_payroll.review.zero_pay_detail",
        days: number_with_precision(flag.args[:days], precision: 2, strip_insignificant_zeros: true))
    when :attendance_above_base
      t("accounting.monthly_payroll.review.attendance_above_base_detail", amount: format_amount(flag.args[:above_cents]))
    when :large_bonus, :large_penalties
      t("accounting.monthly_payroll.review.#{flag.key}_detail", percent: flag.args[:percent])
    when :bonus_without_note
      t("accounting.monthly_payroll.review.bonus_without_note_detail", count: flag.args[:count])
    when :penalties_waived, :old_debt
      t("accounting.monthly_payroll.review.#{flag.key}_detail", amount: format_amount(flag.args[:amount_cents]))
    when :joined_this_month, :left_this_month
      t("accounting.monthly_payroll.review.#{flag.key}_detail", date: l(flag.args[:date]))
    when :changed_after_recording
      parts = flag.args[:parts].map { |p| t("accounting.monthly_payroll.review.parts.#{p}") }
      t("accounting.monthly_payroll.review.changed_after_recording_detail", parts: parts.to_sentence)
    when :paid_more_than_earned
      t("accounting.monthly_payroll.review.paid_more_than_earned_detail",
        paid: format_amount(flag.args[:paid_cents]), earned: format_amount(flag.args[:earned_cents]))
    when :big_change
      t("accounting.monthly_payroll.review.big_change_detail",
        amount: format_amount(flag.args[:previous_cents]),
        month: l(flag.args[:previous_month], format: "%B %Y"))
    else
      t("accounting.monthly_payroll.review.#{flag.key}_detail")
    end
  end

  def notification_type_label(type)
    return t("notifications.types.unknown") if type.blank?

    t("notifications.types.#{type}", default: type.titleize)
  end

  def notification_type_class(type)
    case type
    when "inventory" then "bg-amber-100 text-amber-900"
    when "accounting" then "bg-blue-100 text-blue-900"
    when "sales" then "bg-purple-100 text-purple-900"
    else "bg-gray-100 text-gray-700"
    end
  end

  def notification_type_border_class(type)
    case type
    when "inventory" then "border-amber-200"
    when "accounting" then "border-blue-200"
    when "sales" then "border-purple-200"
    else "border-gray-200"
    end
  end

  def notification_message_key_label(notification)
    key = notification.params["message_key"] || notification.params[:message_key]
    return t("notifications.keys.unknown") if key.blank?

    t("notifications.keys.#{key}", default: key.humanize)
  end

  # A price on a price-change alert. Under one pound it keeps 3 significant
  # digits (0.0213), as two decimals would show a gram's old and new price alike.
  def format_small_price(cents)
    pounds = cents.to_d / 100
    return format_amount(cents.to_d.round) if pounds.zero? || pounds.abs >= 1

    number_with_precision(pounds, precision: 3, significant: true, strip_insignificant_zeros: true)
  end

  # Customer-invoice notifications that name the customer ("<key>_with_customer").
  CUSTOMER_NAMED_INVOICE_KEYS = %w[customer_invoice_stage_entered customer_invoice_payment_pending].freeze

  # customer_names: { invoice_id => name }, preloaded by the list page so older
  # stage notifications (saved before the name was stored) show it without N+1.
  def notification_message(notification, customer_names: nil)
    key = notification.params["message_key"] || notification.params[:message_key]
    legacy = notification.params["message"] || notification.params[:message]
    return legacy if key.blank?

    raw = (notification.params["message_params"] || notification.params[:message_params] || {}).to_h.with_indifferent_access
    if raw[:expires_on].present?
      raw[:date] = date_with_day(Date.parse(raw[:expires_on].to_s), format: :day_month, plain: true)
    end
    if raw[:session_date].present?
      raw[:date] = date_with_day(Date.parse(raw[:session_date].to_s), format: :day_month, plain: true)
    end
    if raw[:handed_over].is_a?(Hash)
      raw[:summary] = raw[:handed_over].filter_map do |kind, count|
        next unless count.to_i.positive?

        "#{t("staff.retirement.handovers.#{kind}.label", default: kind.to_s.humanize)}: #{count}"
      end.to_sentence
    end
    if raw[:variance_cents].present?
      raw[:variance] = format_amount(raw[:variance_cents].to_i)
    end
    %i[counted expected threshold total].each do |field|
      raw[field] = format_amount(raw[:"#{field}_cents"].to_i) if raw[:"#{field}_cents"].present?
    end
    if raw[:variance_kind].present?
      raw[:variance_kind] = t("notifications.variance_kinds.#{raw[:variance_kind]}", default: raw[:variance_kind].to_s)
    end
    if raw[:balance_cents].present?
      raw[:balance] = format_amount(raw[:balance_cents].to_i)
      raw[:paid_ahead] = format_amount(raw[:balance_cents].to_i.abs)
    end
    if raw[:unit].present?
      raw[:unit] = ingredient_unit_label(raw[:unit])
    end
    if raw[:old_price_cents].present?
      raw[:old_price] = format_small_price(raw[:old_price_cents])
    end
    if raw[:new_price_cents].present?
      raw[:new_price] = format_small_price(raw[:new_price_cents])
      # Alerts from before 2026-12-17 carry no unit. Typed by staff, and the
      # message is marked html_safe below.
      if raw[:price_unit].present?
        raw[:new_price] = "#{raw[:new_price]} / #{ERB::Util.html_escape(ingredient_unit_label(raw[:price_unit]))}"
      end
    end
    raw[:on_hand] = ltr_number(raw[:on_hand].to_s) if raw[:on_hand].present?
    if raw[:direction].present?
      raw[:arrow] = raw[:direction] == "up" ? "▲" : "▼"
    end
    if raw[:follow_up_on].present?
      raw[:date] = l(Date.parse(raw[:follow_up_on].to_s), format: :long)
    end
    if raw[:stage].present?
      raw[:stage] = t("sales.customer_invoices.stages.#{raw[:stage]}", default: raw[:stage].to_s.humanize)
    end

    # Replace plain ingredient name, supplier name, and invoice number with links when IDs are stored.
    has_links = false
    if raw[:ingredient_id].present? && raw[:name].present?
      raw[:name] = link_to(raw[:name], admin_inventory_ingredient_path(raw[:ingredient_id]),
                           class: "font-medium text-blue-600 hover:underline").html_safe
      has_links = true
    end
    if raw[:supplier_id].present? && raw[:supplier].present?
      raw[:supplier] = link_to(raw[:supplier], admin_inventory_supplier_path(raw[:supplier_id]),
                               class: "font-medium text-blue-600 hover:underline").html_safe
      has_links = true
    end
    if raw[:vendor_invoice_id].present? && raw[:invoice_number].present?
      raw[:invoice_number] = link_to(raw[:invoice_number], admin_inventory_vendor_invoice_path(raw[:vendor_invoice_id]),
                                     class: "font-medium text-blue-600 hover:underline").html_safe
      has_links = true
    end
    if CUSTOMER_NAMED_INVOICE_KEYS.include?(key) && raw[:customer_invoice_id].present?
      raw[:customer_name] = raw[:customer_name].presence ||
                            (customer_names ? customer_names[raw[:customer_invoice_id].to_s] : CustomerInvoice.find_by(id: raw[:customer_invoice_id])&.customer&.display_name)
      if raw[:customer_name].present?
        key = "#{key}_with_customer"
        # Typed by staff, and the message is marked html_safe below.
        raw[:customer_name] = ERB::Util.html_escape(raw[:customer_name].to_s)
        # Alerts from before 2026-12-20 carry no amount.
        if raw[:collect_cents].present?
          key = "#{key}_and_amount"
          raw[:amount] = format_amount(raw[:collect_cents].to_i)
        end
      end
    end
    if raw[:customer_invoice_id].present? && raw[:invoice_number].present?
      raw[:invoice_number] = link_to(raw[:invoice_number], admin_sales_customer_invoice_path(raw[:customer_invoice_id]),
                                     class: "font-medium text-blue-600 hover:underline").html_safe
      has_links = true
    end

    if raw[:ticket_id].present? && raw[:ticket_number].present?
      raw[:ticket_number] = link_to(raw[:ticket_number], admin_sales_ticket_path(raw[:ticket_id]),
                                    class: "font-medium text-blue-600 hover:underline").html_safe
      # Typed by staff, and the message is marked html_safe below.
      raw[:subject] = ERB::Util.html_escape(raw[:subject].to_s)
      raw[:by] = ERB::Util.html_escape(raw[:by].to_s)
      has_links = true
    end
    if raw[:lead_id].present? && raw[:lead_name].present?
      raw[:lead_name] = link_to(raw[:lead_name], admin_sales_lead_path(raw[:lead_id]),
                                class: "font-medium text-blue-600 hover:underline").html_safe
      has_links = true
    end
    if key == "price_change"
      # Either can be missing: an invoice may have no number.
      source = [raw[:supplier], raw[:invoice_number]].compact_blank.join(t("notifications.source_separator"))
      raw[:source] = source.present? ? " (#{source})" : ""
    end
    # Alerts from before the branch limit carry no counted/expected figures.
    key = "cash_variance_detailed" if key == "cash_variance" && raw[:counted].present?
    if key == "lead_follow_up_due"
      key = ActiveModel::Type::Boolean.new.cast(raw[:overdue]) ? "lead_follow_up_overdue" : "lead_follow_up_due"
    end
    if key == "customer_follow_ups_due"
      raw[:count] = raw[:count].to_i
      key = "customer_follow_ups_due_with_overdue" if raw[:overdue_count].to_i.positive?
    end

    msg = t("notifications.messages.#{key}", **raw.symbolize_keys, default: legacy)
    has_links ? msg.html_safe : msg
  end

  def account_type_classes(account_type)
    case account_type
    when "asset"     then "bg-blue-100 text-blue-700 border border-blue-200"
    when "liability" then "bg-red-100 text-red-700 border border-red-200"
    when "equity"    then "bg-emerald-100 text-emerald-700 border border-emerald-200"
    when "revenue"   then "bg-teal-100 text-teal-700 border border-teal-200"
    when "expense"   then "bg-orange-100 text-orange-700 border border-orange-200"
    else                  "bg-gray-100 text-gray-600 border border-gray-200"
    end
  end

  def user_role_border_class(role)
    case role
    when "owner" then "border-purple-200"
    when "manager" then "border-blue-200"
    when "accountant" then "border-teal-200"
    when "cashier" then "border-green-200"
    when "kitchen" then "border-orange-200"
    else "border-gray-200"
    end
  end

  private

  def fallback_je_source_label(je)
    generic_source_label(je.source_record_type, je.source_record_id)
  end
end
