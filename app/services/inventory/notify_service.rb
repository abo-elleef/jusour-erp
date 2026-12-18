# frozen_string_literal: true

module Inventory
  class NotifyService
    # path: an /admin/ page for "Open" when the notification is not about one
    # ingredient (Notification#target_path).
    def self.deliver_to_managers(message_key:, message_params: {}, ingredient: nil, path: nil)
      User.where(role: %w[owner manager]).find_each do |user|
        Notification.deliver!(
          recipient: user,
          company: user.company,
          notification_type: "inventory",
          params: {
            message_key: message_key,
            message_params: message_params.deep_stringify_keys,
            ingredient_id: ingredient&.id,
            path: path
          }.compact
        )
      end
    end
  end
end
