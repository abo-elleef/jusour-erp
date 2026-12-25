# frozen_string_literal: true

# Reading a checkout from online_order_controller.js, shared by the public menu
# (customers) and the call-center screen (staff typing for a customer).
module OnlineOrderParams
  extend ActiveSupport::Concern

  # The checkout posts multipart form data, because a prepaid order carries the
  # payment screenshot: the order itself arrives as one JSON field ("order") next
  # to the file. A plain JSON body (an older open tab) is still read.
  # A cart line: split_quantities is { option id => pieces } for a split
  # group (12 pieces: 4 hot + 8 cold).
  ITEM_FIELDS = [:menu_item_id, :combo_id, :quantity, :notes, { modifier_ids: [], split_quantities: {} }].freeze
  ORDER_FIELDS = [:customer_name, :phone, :fulfillment, :delivery_area_id, :address, :note, :payment_method,
                  :website, :started_at, :submission_key, { items: ITEM_FIELDS, upsell: { shown: [], accepted: [] } }].freeze

  private

  def order_params
    source = params[:order].is_a?(String) ? ActionController::Parameters.new(parse_order_json) : params
    permitted = source.permit(*ORDER_FIELDS)
    permitted[:payment_proof_image] = params[:payment_proof_image] if params[:payment_proof_image].respond_to?(:content_type)
    permitted
  end

  def parse_order_json
    parsed = JSON.parse(params[:order])
    parsed.is_a?(Hash) ? parsed : {}
  rescue JSON::ParserError
    {}
  end

  def cart_items
    Array(params.permit(items: ITEM_FIELDS)[:items])
      .map { |item| item.to_h }
  end

  # Checkout preview: prices the cart and the delivery fee, saves nothing.
  # limits: extra keys for the total (see Public::OnlineOrdersController#checkout_limits).
  def render_quote(location, limits: ->(_total_cents) { {} })
    area = location.delivery_areas.active.find_by(id: params[:delivery_area_id]) if params[:fulfillment] == "delivery"
    result = Orders::QuoteService.call(location: location, items: cart_items, **DeliveryArea.fee_quote(area))
    render json: {
      lines: result.lines.map { |line| { name: line.name, quantity: line.quantity, total: helpers.format_money(line.line_total_cents - line.discount_cents), offer: line.cheapest_free&.offer&.name } },
      errors: result.errors.transform_values { |code| t("public.online_order.line_errors.#{code}") },
      subtotal: helpers.format_money(result.subtotal_cents - result.discount_cents),
      delivery_fee: helpers.format_money(result.delivery_fee_cents),
      delivery_fee_before: (helpers.format_money(result.delivery_fee_cents + result.delivery_fee_discount_cents) if result.delivery_fee_discount_cents.positive?),
      total: helpers.format_money(result.total_cents),
      **limits.call(result.total_cents)
    }
  end

  def online_order_error_message(result)
    key = "public.online_order.errors.#{result.error}"
    case result.error
    when :too_large, :prepay_required then t(key, max: helpers.format_money(result.details["max_cents"]))
    when :bad_items then t(key, count: result.details.size)
    else t(key, default: t("public.online_order.errors.generic"))
    end
  end
end
