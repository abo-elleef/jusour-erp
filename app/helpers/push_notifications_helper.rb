# frozen_string_literal: true

module PushNotificationsHelper
  # Whether the server has this device saved for push (the cookie set by
  # Admin::PushSubscriptionsController, removed on sign-out). No query: a device
  # the push service dropped is saved again when the cookie expires.
  def push_registered_on_this_device?
    cookies.signed[Admin::PushSubscriptionsController::COOKIE].present?
  end
end
