# frozen_string_literal: true

module MenuFunnelsHelper
  # The name of a row of ::Accounting::MenuCheckoutStopsService (a stop or a refusal).
  def menu_checkout_reason(row)
    scope = "accounting.menu_funnels"
    kind = row.respond_to?(:kind) ? row.kind : "refusal"
    case kind
    when "refusal" then t("#{scope}.refusal_codes.#{row.code}")
    when "field" then t("#{scope}.stops.at_field", field: t("#{scope}.fields.#{row.code}"))
    else t("#{scope}.stops.#{kind}")
    end
  end
end
