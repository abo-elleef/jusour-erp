# frozen_string_literal: true

module Discounts
  # A discount the cashier types at the register: a percentage or an amount off
  # the whole order, taken from its items after promos and coupons. One per
  # order; giving another replaces it.
  #
  # Up to Setting.pos_discount_max_percent it goes straight on. Above it the
  # branch's discount PIN is needed from everyone, owners and managers
  # included. An amount counts by the share of the order it takes.
  #
  #   Discounts::CashierDiscountService.apply(order:, user:, discount_type:, value:, reason:, pin:)
  #   Discounts::CashierDiscountService.remove(order:, user:)
  #
  # Both raise Error with a message for the cashier when refused.
  class CashierDiscountService
    class Error < StandardError; end

    def self.apply(**args)
      new(**args).apply
    end

    def self.remove(order:, user:)
      new(order: order, user: user).remove
    end

    def initialize(order:, user:, discount_type: nil, value: nil, reason: nil, pin: nil)
      @order = order
      @user = user
      @discount_type = discount_type.to_s
      @value = parse_number(value)
      @reason = reason.to_s.strip.presence
      @pin = pin.to_s.strip
    end

    def apply
      raise Error, t("disabled") unless Setting.pos_discount_enabled?

      @order.with_lock do
        ensure_editable!
        raise Error, t("type_invalid") unless OrderDiscount::TYPES.include?(@discount_type)

        @order.recalculate_totals!
        base = @order.cashier_discount_base_cents
        raise Error, t("nothing_to_discount") unless base.positive?

        percent, requested, amount = measure(base)
        over_limit = percent > Setting.pos_discount_max_percent
        check_pin! if over_limit

        @order.order_discounts.cashier.destroy_all
        @order.order_discounts.create!(
          description: I18n.t("pos.discount.description"),
          discount_type: @discount_type,
          percent: (@discount_type == "percentage" ? percent : nil),
          requested_amount_cents: requested,
          amount_cents: amount,
          reason: @reason,
          applied_by: @user,
          pin_approved: over_limit
        )
        @order.recalculate_totals!
        AuditLogEntry.record!(action: over_limit ? "order.discount_with_pin" : "order.discount",
                              record: @order, user: @user,
                              changes_snapshot: { discount_type: @discount_type, value: @value.to_s,
                                                  amount_cents: amount, percent: percent.to_s, reason: @reason })
      end
      @order
    end

    def remove
      @order.with_lock do
        ensure_editable!
        removed = @order.order_discounts.cashier.destroy_all
        if removed.any?
          @order.recalculate_totals!
          AuditLogEntry.record!(action: "order.discount_removed", record: @order, user: @user,
                                changes_snapshot: { amount_cents: removed.sum(&:amount_cents) })
        end
      end
      @order
    end

    private

    def ensure_editable!
      raise Error, t("not_editable") unless @order.cashier_discount_editable?
      raise Error, t("nothing_to_discount") if @order.order_items.empty?
    end

    # [percent of the base, amount typed (amount discounts), amount taken now].
    def measure(base)
      raise Error, t("value_invalid") unless @value&.positive?

      if @discount_type == "percentage"
        raise Error, t("percent_too_high") if @value > 100

        percent = @value.round(2)
        [percent, nil, (base * percent / 100).round]
      else
        cents = (@value * 100).round
        raise Error, t("amount_too_high") if cents > base

        [(cents.to_d * 100 / base).round(2), cents, cents]
      end
    end

    def check_pin!
      location = @order.location
      raise Error, t("pin_not_set") unless location&.discount_pin_configured?
      raise Error, t("pin_locked") if location.discount_pin_locked?
      raise Error, t("pin_required", limit: format("%g", Setting.pos_discount_max_percent)) if @pin.blank?
      return if location.verify_discount_pin(@pin)

      raise Error, location.discount_pin_locked? ? t("pin_locked") : t("wrong_pin")
    end

    # Arabic-Indic digits and the Arabic decimal mark are accepted, as in every
    # amount field.
    def parse_number(raw)
      text = raw.to_s.tr("٠١٢٣٤٥٦٧٨٩۰۱۲۳۴۵۶۷۸۹٫", "01234567890123456789.").delete(",").strip
      return nil unless text.match?(/\A\d+(\.\d+)?\z/)

      text.to_d
    end

    def t(key, **opts)
      I18n.t("pos.discount.errors.#{key}", **opts)
    end
  end
end
