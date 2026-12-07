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
    "fulfillment_method" => "fulfillment_methods"
  }.freeze

  # Dot colour per kind.
  TIMELINE_DOT_CLASSES = {
    created: "bg-gray-400",
    edited: "bg-gray-400",
    submitted_for_approval: "bg-blue-500",
    payment_approved: "bg-green-500",
    payment_rejected: "bg-red-500",
    confirmed: "bg-green-500",
    shipped: "bg-amber-500",
    shipping_completed: "bg-green-500",
    shipping_updated: "bg-amber-400",
    voided: "bg-red-500",
    payment_received: "bg-green-500",
    payment_removed: "bg-red-500",
    credit_note: "bg-purple-500",
    payment_proof_attached: "bg-blue-400",
    waybill_attached: "bg-amber-400",
    status_changed: "bg-gray-400"
  }.freeze

  def timeline_dot_class(event)
    TIMELINE_DOT_CLASSES.fetch(event.kind, "bg-gray-400")
  end

  def timeline_title(event)
    t("sales.customer_invoices.timeline.kinds.#{event.kind}")
  end

  # [{ label:, from:, to: }] — only fields worth showing.
  def timeline_field_rows(event)
    event.changes.filter_map do |field, (from, to)|
      next if TIMELINE_HIDDEN_FIELDS.include?(field)

      {
        label: t("sales.customer_invoices.timeline.fields.#{field}", default: field.humanize),
        from: timeline_value(field, from),
        to: timeline_value(field, to)
      }
    end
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
    when /_cents\z/ then format_amount(value.to_i)
    when "invoice_date"
      date = value.is_a?(String) ? Date.parse(value) : value
      l(date.to_date, format: :long)
    else value.to_s
    end
  rescue ArgumentError, TypeError
    value.to_s
  end
end
