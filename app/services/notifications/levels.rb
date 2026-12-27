# frozen_string_literal: true

module Notifications
  # How a notification reaches the user, per kind (message_key):
  #
  #   alert — the card stays until opened or closed, and rings.
  #   popup — the card shows with a soft tone and fades after a few seconds.
  #   quiet — only the bell count goes up.
  #   none  — off: the notification is not created at all (Notification.deliver!).
  #
  # Defaults live here; the owner can override any kind for the company on the
  # Settings page (company_settings.notification_levels, overrides only).
  module Levels
    module_function

    LEVELS = %w[alert popup quiet none].freeze
    FALLBACK = "popup"

    DEFAULTS = {
      "customer_invoice_stage_entered" => "alert",
      "customer_invoice_payment_pending" => "alert",
      "storefront_order_received" => "alert",
      "storefront_order_proof_received" => "alert",
      "storefront_order_paid" => "alert",
      "storefront_order_needs_attention" => "alert",
      "lead_follow_up_due" => "popup",
      "customer_follow_ups_due" => "popup",
      "ticket_assigned" => "alert",
      "ticket_resolved" => "popup",
      "ticket_commented" => "popup",
      # A manager's feedback on a rep's activity: stays until the rep opens it.
      "activity_commented" => "alert",
      "staff_handover_to_you" => "alert",
      "staff_work_moved_to_you" => "alert",
      "cash_variance" => "alert",
      "drawer_shortage_moved_to_you" => "alert",
      "drawer_shortage_moved_off_you" => "popup",
      "vendor_balance_negative" => "alert",
      "price_change" => "popup",
      "batch_expiring" => "popup",
      "overtime_shift" => "popup",
      "overtime_weekly" => "popup",
      "low_stock" => "quiet",
      "low_stock_digest" => "popup",
      "automatic_manufacturing_short" => "popup"
    }.freeze

    KEYS = DEFAULTS.keys.freeze

    # The level for one kind in the current company.
    def for(message_key, overrides: self.overrides)
      key = message_key.to_s
      level = overrides[key]
      return level if LEVELS.include?(level)

      DEFAULTS.fetch(key, FALLBACK)
    end

    # False when the company turned this kind off.
    def enabled?(message_key, company:)
      setting = CompanySetting.unscoped.find_by(company_id: company.id)
      self.for(message_key, overrides: setting&.notification_levels || {}) != "none"
    end

    # Every kind with its level, for the Settings form.
    def all
      current = overrides
      KEYS.index_with { |key| self.for(key, overrides: current) }
    end

    # What to store from the Settings form: known kinds and valid levels only,
    # and nothing that just repeats the default.
    def sanitize(params)
      params.to_h.each_with_object({}) do |(key, level), out|
        key = key.to_s
        level = level.to_s
        next unless KEYS.include?(key) && LEVELS.include?(level)
        next if DEFAULTS[key] == level

        out[key] = level
      end
    end

    def overrides
      CompanySetting.current&.notification_levels || {}
    end
  end
end
