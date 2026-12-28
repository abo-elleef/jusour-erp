# frozen_string_literal: true

# Turns Sales::CustomerInvoiceTimeline events into readable text for the
# invoice page's Timeline section.
module CustomerInvoiceTimelineHelper
  TIMELINE_HIDDEN_FIELDS = %w[company_id created_at updated_at legacy_number user_id].freeze

  TIMELINE_ASSOCIATIONS = {
    "customer_id" => ["Customer", :display_name],
    "location_id" => ["Location", :name],
    "salesperson_id" => ["User", :name],
    "shipping_company_id" => ["ShippingCompany", :name],
    "sales_payment_method_id" => ["Sales::PaymentMethod", :name],
    "treasury_id" => ["Treasury", :name]
  }.freeze

  TIMELINE_ENUM_SCOPES = {
    "status" => "statuses",
    "payment_status" => "payment_statuses",
    "shipping_status" => "shipping_statuses",
    "payment_method" => "payment_methods",
    "fulfillment_method" => "fulfillment_methods",
    "discount_type" => "discount.types"
  }.freeze

  # Status fields a step's own title already states ("Shipped", "Delivered",
  # "Confirmed"); showing them again as old → new is noise.
  TIMELINE_STEP_IMPLIED_FIELDS = %w[shipping_status payment_status].freeze
  TIMELINE_FIELDS_SHOWN_IN_FULL = %i[edited status_changed shipping_updated].freeze

  # Icon bubble per kind: [tone, icon].
  TIMELINE_STYLES = {
    created: %i[gray plus],
    edited: %i[gray pencil],
    submitted_for_approval: %i[blue send],
    payment_approved: %i[green check],
    payment_rejected: %i[red cross],
    payments_withdrawn: %i[gray pencil],
    confirmed: %i[green check],
    status_changed: %i[gray pencil],
    shipped: %i[amber truck],
    shipping_updated: %i[amber truck],
    shipping_completed: %i[green check],
    voided: %i[red cross],
    payment_received: %i[green money],
    payment_removed: %i[red money],
    credit_note: %i[purple money],
    payment_proof_attached: %i[blue photo],
    waybill_attached: %i[amber photo]
  }.freeze

  TIMELINE_TONES = {
    gray: "bg-gray-100 text-gray-600 ring-gray-200",
    blue: "bg-blue-50 text-blue-600 ring-blue-200",
    green: "bg-green-50 text-green-600 ring-green-200",
    amber: "bg-amber-50 text-amber-600 ring-amber-200",
    red: "bg-red-50 text-red-600 ring-red-200",
    purple: "bg-purple-50 text-purple-600 ring-purple-200"
  }.freeze

  # Heroicons (20px, solid).
  TIMELINE_ICON_PATHS = {
    plus: "M10.75 4.75a.75.75 0 0 0-1.5 0v4.5h-4.5a.75.75 0 0 0 0 1.5h4.5v4.5a.75.75 0 0 0 1.5 0v-4.5h4.5a.75.75 0 0 0 0-1.5h-4.5v-4.5Z",
    pencil: "m5.433 13.917 1.262-3.155A4 4 0 0 1 7.58 9.42l6.92-6.918a2.121 2.121 0 0 1 3 3l-6.92 6.918c-.383.383-.84.685-1.343.886l-3.154 1.262a.5.5 0 0 1-.65-.65Z",
    check: "M16.704 4.153a.75.75 0 0 1 .143 1.052l-8 10.5a.75.75 0 0 1-1.127.075l-4.5-4.5a.75.75 0 0 1 1.06-1.06l3.894 3.893 7.48-9.817a.75.75 0 0 1 1.05-.143Z",
    cross: "M6.28 5.22a.75.75 0 0 0-1.06 1.06L8.94 10l-3.72 3.72a.75.75 0 1 0 1.06 1.06L10 11.06l3.72 3.72a.75.75 0 1 0 1.06-1.06L11.06 10l3.72-3.72a.75.75 0 0 0-1.06-1.06L10 8.94 6.28 5.22Z",
    send: "M3.105 2.288a.75.75 0 0 0-.826.95l1.414 4.926A1.5 1.5 0 0 0 5.135 9.25h6.115a.75.75 0 0 1 0 1.5H5.135a1.5 1.5 0 0 0-1.442 1.086l-1.414 4.926a.75.75 0 0 0 .826.95 28.897 28.897 0 0 0 15.293-7.155.75.75 0 0 0 0-1.114A28.897 28.897 0 0 0 3.105 2.288Z",
    truck: "M6.5 3c-1.051 0-2.093.04-3.125.117A1.49 1.49 0 0 0 2 4.607V10.5h9V4.606c0-.771-.59-1.43-1.375-1.489A41.568 41.568 0 0 0 6.5 3ZM2 12v2.5A1.5 1.5 0 0 0 3.5 16h.041a3 3 0 0 1 5.918 0h.791a.75.75 0 0 0 .75-.75V12H2ZM6.5 18a1.5 1.5 0 1 0 0-3 1.5 1.5 0 0 0 0 3ZM13.25 5a.75.75 0 0 0-.75.75v8.514a3.001 3.001 0 0 1 4.893 1.44c.37-.275.61-.719.595-1.227a24.905 24.905 0 0 0-1.784-8.549A1.486 1.486 0 0 0 14.823 5H13.25ZM14.5 18a1.5 1.5 0 1 0 0-3 1.5 1.5 0 0 0 0 3Z",
    money: "M1 4a1 1 0 0 1 1-1h16a1 1 0 0 1 1 1v8a1 1 0 0 1-1 1H2a1 1 0 0 1-1-1V4Zm12 4a3 3 0 1 1-6 0 3 3 0 0 1 6 0ZM4 9a1 1 0 1 0 0-2 1 1 0 0 0 0 2Zm13-1a1 1 0 1 1-2 0 1 1 0 0 1 2 0ZM1.75 14.5a.75.75 0 0 0 0 1.5c4.417 0 8.693.603 12.749 1.73 1.111.309 2.251-.512 2.251-1.696v-.784a.75.75 0 0 0-1.5 0v.784a.272.272 0 0 1-.35.25A49.043 49.043 0 0 0 1.75 14.5Z",
    photo: "M1 5.25A2.25 2.25 0 0 1 3.25 3h13.5A2.25 2.25 0 0 1 19 5.25v9.5A2.25 2.25 0 0 1 16.75 17H3.25A2.25 2.25 0 0 1 1 14.75v-9.5Zm1.5 5.81v3.69c0 .414.336.75.75.75h13.5a.75.75 0 0 0 .75-.75v-2.69l-2.22-2.219a.75.75 0 0 0-1.06 0l-1.91 1.909.47.47a.75.75 0 1 1-1.06 1.06L6.53 8.091a.75.75 0 0 0-1.06 0l-2.97 2.97ZM12 7a1 1 0 1 1-2 0 1 1 0 0 1 2 0Z"
  }.freeze

  def timeline_icon(event)
    tone, icon = TIMELINE_STYLES.fetch(event.kind, %i[gray pencil])
    tag.span(class: "relative z-10 flex h-8 w-8 shrink-0 items-center justify-center rounded-full ring-4 ring-white #{TIMELINE_TONES.fetch(tone)}") do
      tag.svg(viewBox: "0 0 20 20", fill: "currentColor", class: "h-4 w-4", "aria-hidden": "true") do
        tag.path("fill-rule": "evenodd", "clip-rule": "evenodd", d: TIMELINE_ICON_PATHS.fetch(icon))
      end
    end
  end

  def timeline_title(event)
    t("sales.customer_invoices.timeline.kinds.#{event.kind}")
  end

  # [{ label:, kind: :set | :change | :cleared, from:, to: }]. A step drops the
  # status fields its title already says. A value appearing from nothing (or
  # from zero money) reads as "set", not "— → value".
  def timeline_field_rows(event)
    hidden = TIMELINE_HIDDEN_FIELDS
    hidden += TIMELINE_STEP_IMPLIED_FIELDS unless TIMELINE_FIELDS_SHOWN_IN_FULL.include?(event.kind)
    event.changes.filter_map do |field, (from, to)|
      next if hidden.include?(field)

      label = t("sales.customer_invoices.timeline.fields.#{field}", default: field.humanize)
      if timeline_blank_value?(field, from)
        { label: label, kind: :set, to: timeline_value(field, to) }
      elsif timeline_blank_value?(field, to)
        { label: label, kind: :cleared, from: timeline_value(field, from) }
      else
        { label: label, kind: :change, from: timeline_value(field, from), to: timeline_value(field, to) }
      end
    end
  end

  def timeline_blank_value?(field, value)
    value.nil? || value == "" || (field.end_with?("_cents") && value.to_i.zero?)
  end

  # The photo an image event refers to — the current one (a later upload
  # replaces it, so an older entry shows the latest photo).
  def timeline_image(invoice, event)
    attachment = case event.kind
                 when :payment_proof_attached then invoice.payment_proof_image
                 when :waybill_attached then invoice.waybill_image
                 end
    attachment if attachment&.attached?
  end

  def timeline_line_text(change)
    product = change[:product] || t("accounting.shared.em_dash")
    qty_from, qty_to = change[:quantity]
    price_from, price_to = change[:unit_price_cents]
    case change[:action]
    when :create
      t("sales.customer_invoices.timeline.line_added", product: product,
        quantity: sales_quantity_value(qty_to.to_d), price: format_amount(price_to.to_i))
    when :destroy
      t("sales.customer_invoices.timeline.line_removed", product: product)
    else
      parts = []
      if qty_to
        parts << t("sales.customer_invoices.timeline.line_quantity",
                   from: sales_quantity_value(qty_from.to_d), to: sales_quantity_value(qty_to.to_d))
      end
      if price_to
        parts << t("sales.customer_invoices.timeline.line_price",
                   from: format_amount(price_from.to_i), to: format_amount(price_to.to_i))
      end
      return nil if parts.empty?

      t("sales.customer_invoices.timeline.line_changed", product: product, changes: parts.join(" · "))
    end
  end

  def timeline_value(field, value)
    return t("accounting.shared.em_dash") if value.nil? || value == ""

    if TIMELINE_ASSOCIATIONS.key?(field)
      klass_name, attr = TIMELINE_ASSOCIATIONS.fetch(field)
      record = klass_name.constantize.unscoped.find_by(id: value)
      return record ? record.public_send(attr) : t("accounting.shared.em_dash")
    end
    if TIMELINE_ENUM_SCOPES.key?(field)
      return t("sales.customer_invoices.#{TIMELINE_ENUM_SCOPES.fetch(field)}.#{value}", default: value.to_s)
    end

    case field
    when "use_customer_credit" then t("sales.customer_invoices.timeline.#{value ? "yes_value" : "no_value"}")
    when /_cents\z/ then format_amount(value.to_i)
    when "discount_percent" then "#{value.to_d.to_s("F").sub(/\.0\z/, "")}%"
    when "invoice_date"
      date = value.is_a?(String) ? Date.parse(value) : value
      l(date.to_date, format: :long)
    else value.to_s
    end
  rescue ArgumentError, TypeError
    value.to_s
  end
end
