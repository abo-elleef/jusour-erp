# frozen_string_literal: true

module Notifications
  # Sends a new notification to every device its recipient turned push on for,
  # so it reaches their phone even when Jusour is closed. Runs next to
  # BroadcastJob (the live card in open tabs) and follows the same per-kind
  # level: quiet kinds only move the bell count, so they are not pushed.
  class PushJob < ApplicationJob
    queue_as :default

    def perform(notification_id)
      return unless PushSubscription.configured?

      notification = Notification.unscoped_by_company.find_by(id: notification_id)
      return if notification.nil? || !notification.unread? || notification.recipient_type != "User"

      user = User.unscoped_by_company.find_by(id: notification.recipient_id)
      return if user.nil? || !user.active?

      Current.set(company: user.company) do
        level = Levels.for(notification.params&.dig("message_key"))
        next if level == "quiet"

        subscriptions = user.push_subscriptions.to_a
        messages = subscriptions.map(&:locale).uniq.index_with do |locale|
          Push.payload(notification, locale: locale, level: level).to_json
        end
        subscriptions.each do |subscription|
          Push.deliver(subscription, messages.fetch(subscription.locale), level: level)
        end
      end
    end
  end
end
