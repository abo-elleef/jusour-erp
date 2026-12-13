# frozen_string_literal: true

# Client insights wording: a restaurant's page (@restaurant, read from orders)
# says "order" where the distribution page says "invoice". A key under
# sales.customer_insights.restaurant overrides the same key for restaurants.
module CustomerInsightsHelper
  def ci_t(key, **options)
    if @restaurant
      override = "sales.customer_insights.restaurant.#{key}"
      return t(override, **options) if I18n.exists?(override, I18n.locale)
    end
    t("sales.customer_insights.#{key}", **options)
  end

  # The label of an At risk "lost after" choice: months for invoices, days for
  # orders (14 → "2 weeks", 30 → "1 month").
  def ci_lost_after_label(value)
    if @restaurant
      return t("sales.customer_insights.at_risk_period.weeks", count: value / 7) if value < 30

      return t("sales.customer_insights.at_risk_period.months", count: value / 30)
    end
    t("sales.customer_insights.at_risk_period.months", count: value)
  end
end
