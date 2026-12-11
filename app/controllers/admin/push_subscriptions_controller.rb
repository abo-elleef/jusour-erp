# frozen_string_literal: true

module Admin
  # Turns push notifications on or off for the device the request comes from
  # (push_notifications_controller.js). The device is remembered in a signed
  # cookie, so signing out can remove it (config/initializers/push_on_logout.rb)
  # and the next person on a shared tablet does not get the last one's alerts.
  class PushSubscriptionsController < BaseController
    COOKIE = :push_subscription_id

    def create
      return head :not_found unless PushSubscription.configured?

      subscription = PushSubscription.register!(
        user: current_user,
        endpoint: params[:endpoint],
        p256dh: params.dig(:keys, :p256dh),
        auth: params.dig(:keys, :auth),
        locale: I18n.locale,
        user_agent: request.user_agent
      )
      cookies.signed[COOKIE] = { value: subscription.id, expires: 30.days, httponly: true, same_site: :lax }
      head :created
    rescue ActiveRecord::RecordInvalid
      head :unprocessable_entity
    end

    def destroy
      current_user.push_subscriptions.where(endpoint: params[:endpoint].to_s).delete_all if params[:endpoint].present?
      if (id = cookies.signed[COOKIE])
        current_user.push_subscriptions.where(id: id).delete_all
      end
      cookies.delete(COOKIE)
      head :no_content
    end
  end
end
