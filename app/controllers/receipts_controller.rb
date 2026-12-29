# frozen_string_literal: true

# The online receipt, opened from the SMS link or the QR on the printed receipt.
# Anonymous: the unguessable receipt token is the only key.
class ReceiptsController < ApplicationController
  include HiddenFromSearch

  skip_before_action :authenticate_user!
  before_action :set_order

  def show
    @claimed_phone = flash[:claimed_phone]
    render layout: "receipt"
  end

  # The guest links the order to their phone (Orders::ClaimReceiptService).
  def claim
    result = Orders::ClaimReceiptService.call(order: @order, phone: params[:phone], name: params[:name])
    if result.success?
      redirect_to receipt_path(token: @order.receipt_token), flash: { claimed_phone: masked(result.customer.phone) }
    else
      # Back with what they typed, so a small mistake is fixed, not retyped.
      redirect_to receipt_path(token: @order.receipt_token), alert: result.error,
                  flash: { claim_phone: params[:phone].to_s.first(20), claim_name: params[:name].to_s.first(60) }
    end
  end

  private

  def set_order
    @order = receipt_order || raise(ActiveRecord::RecordNotFound)
    Current.company = @order.company
  end

  def receipt_order
    return @receipt_order if defined?(@receipt_order)

    @receipt_order = Order.unscoped.find_by(receipt_token: params[:token])
  end

  # Guests read the receipt in the restaurant's language unless they chose one.
  def resolve_locale
    return super if params[:locale].present? || session[:locale].present?

    locale = receipt_order&.company&.locale&.to_sym
    I18n.available_locales.include?(locale) ? locale : super
  end

  # Whoever holds the receipt sees only the last digits of the number it went to,
  # never a name: the phone may belong to a customer they do not know.
  def masked(phone)
    phone.to_s.sub(/\A(.*)(\d{3})\z/) { ("•" * Regexp.last_match(1).length) + Regexp.last_match(2) }
  end
end
