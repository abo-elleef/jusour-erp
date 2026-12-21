# frozen_string_literal: true

# Signing out stops push notifications on that device: the device saved by
# Admin::PushSubscriptionsController is removed, so a shared phone or tablet
# does not keep receiving the previous user's notifications. Signing back in
# turns it on again by itself while the browser still allows notifications.
Warden::Manager.before_logout do |user, auth, _opts|
  jar = ActionDispatch::Request.new(auth.env).cookie_jar
  id = jar.signed[Admin::PushSubscriptionsController::COOKIE]
  PushSubscription.unscoped_by_company.where(id: id, user_id: user.id).delete_all if id.present? && user
  jar.delete(Admin::PushSubscriptionsController::COOKIE)
end
