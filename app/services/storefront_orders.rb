# frozen_string_literal: true

# Storefront checkout for distribution companies: a visitor's basket becomes a
# StorefrontOrderRequest, which sales converts into a normal CustomerInvoice.
module StorefrontOrders
  module_function

  # Areas a branch delivers storefront orders to: active, and served by a
  # courier — a delivery invoice can't be saved without a shipping company.
  def delivery_areas_for(location)
    location.delivery_areas.active.where.not(shipping_company_id: nil).ordered
  end

  # Who reviews storefront orders: the owner, anyone who sees all sales, and the
  # storefront's web rep (who owns them).
  def reviewer?(user, storefront = Storefront.first)
    return false if user.nil?

    user.owner? || user.can?("sales:see_all") || (storefront.present? && storefront.web_rep_user_id == user.id)
  end

  # Named methods (InstaPay, Vodafone Cash, ...) a visitor may pick — only the
  # ones switched on for the website (never a counter card machine by accident).
  def payment_methods
    Sales::PaymentMethod.active.manual.where(storefront_enabled: true).ordered
  end
end
