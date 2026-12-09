# frozen_string_literal: true

module Pos
  # The upsell popup's one request (pos_upsell_controller.js), sent when the
  # cashier carries on: adds the ticked suggestions to the cart and records which
  # suggestions were shown and which were taken (UpsellEvent). It also marks the
  # order as offered, so Place or Charge again doesn't show the popup twice.
  #
  # With nothing ticked the register doesn't wait for this, and Place may already
  # have locked the order when it arrives: then it only records.
  class UpsellsController < ApplicationController
    include PosLocationScoped
    include OpenDrawerGate
    include PosCart

    before_action :require_pos_access!

    def create
      @order = Order.find_by(id: params[:order_id])
      return head(:not_found) unless @order

      authorize @order, :show?
      rules = UpsellRule.where(id: Array(params[:shown]).first(UpsellSettings.current.max_shown)).includes(:menu_item).to_a
      accepted_ids = Array(params[:accepted]).map(&:to_s) & rules.map(&:id)

      if accepted_ids.any?
        cart = pos_cart_order
        return refuse(t("pos.upsell.order_locked")) unless cart&.id == @order.id && @order.draft?
        return require_open_drawer_to_order!(location: current_pos_location) unless current_user.open_cash_drawer_session(location: current_pos_location)

        authorize @order, :update?
      end

      @order.with_lock do
        rules.each { |rule| record(rule, accepted: accepted_ids.include?(rule.id)) }
        @order.update_columns(upsell_offered_at: Time.current) if @order.upsell_offered_at.nil?
        @order.recalculate_totals! if accepted_ids.any?
      end

      return head(:no_content) if accepted_ids.empty?

      respond_to do |format|
        format.turbo_stream { render "pos/order_items/create" }
        format.any { head :no_content }
      end
    end

    private

    def record(rule, accepted:)
      event = @order.upsell_events.find_or_initialize_by(upsell_rule: rule)
      event.assign_attributes(menu_item_id: rule.menu_item_id, modifier_id: rule.modifier_id,
                              user: current_user, location: @order.location)
      if accepted && event.accepted_at.nil?
        line = add_line(rule)
        if line
          event.accepted_at = Time.current
          event.price_cents = line.line_total_cents - line.discount_cents
        end
      end
      event.save!
    end

    # Prices come from the database, like any add (Orders::ResolveLine). An item
    # turned off at this branch since the page loaded is skipped.
    def add_line(rule)
      line = Orders::ResolveLine.call(location: @order.location, menu_item_id: rule.menu_item_id,
                                      modifier_ids: [rule.modifier_id].compact)
      @added_item = Orders::AddLineService.call(order: @order, line: line)
      line
    rescue Orders::ResolveLine::Invalid
      nil
    end

    def refuse(message)
      respond_to do |format|
        format.turbo_stream do
          render turbo_stream: turbo_stream.append("toast-container", partial: "shared/toast",
                                                                        locals: { message: message, type: :alert }),
                 status: :unprocessable_entity
        end
        format.any { head :unprocessable_entity }
      end
    end

    def require_pos_access!
      head :forbidden unless current_user&.can_access_pos?
    end
  end
end
