# frozen_string_literal: true

module Notifications
  # Sends one notification to one device through the browser vendor's push
  # service (Web Push). The service worker (public/service-worker.js) shows it.
  #
  # The text is rendered in the language the device chose when it subscribed,
  # since a phone sitting in a pocket has no page to read the locale from.
  module Push
    module_function

    BODY_LIMIT = 300 # push messages are capped at about 4 KB once encrypted
    TTL = 24.hours.to_i # the push service drops it if the phone stays off longer

    # true when delivered or the device is gone (row removed); false on a
    # failure worth knowing about (logged, not raised, so one bad device does
    # not stop the others or retry the whole job).
    #
    # message: the JSON from #payload, built before any device is sent to, so a
    # text that fails to render fails the job before anyone was notified (a
    # retry then cannot notify the same phone twice).
    def deliver(subscription, message, level:)
      WebPush.payload_send(
        message: message,
        endpoint: subscription.endpoint,
        p256dh: subscription.p256dh_key,
        auth: subscription.auth_key,
        vapid: PushSubscription.vapid,
        ttl: TTL,
        urgency: level == "alert" ? "high" : "normal",
        open_timeout: 5,
        read_timeout: 5
      )
      subscription.update_column(:last_used_at, Time.current)
      true
    rescue WebPush::ExpiredSubscription, WebPush::InvalidSubscription
      # The user removed the app, cleared site data or blocked notifications.
      subscription.destroy
      true
    rescue WebPush::Error, Net::OpenTimeout, Net::ReadTimeout, SocketError, SystemCallError, OpenSSL::SSL::SSLError => e
      Rails.logger.warn("[push] #{e.class} for subscription #{subscription.id}: #{e.message.to_s.first(200)}")
      false
    end

    TITLE = "<%= notification_message_key_label(notification) %>"
    BODY = "<%= notification_message(notification) %>"

    # The same helpers the live card uses, rendered the way Turbo broadcasts are
    # (so route helpers work outside a request), then turned into plain text:
    # a phone notification shows no HTML.
    def plain_text(template, notification)
      html = ApplicationController.render(inline: template, locals: { notification: notification })
      CGI.unescapeHTML(ActionController::Base.helpers.strip_tags(html)).squish
    end

    def payload(notification, locale:, level:)
      locale = locale.presence || I18n.default_locale
      I18n.with_locale(locale) do
        {
          title: plain_text(TITLE, notification),
          body: plain_text(BODY, notification).truncate(BODY_LIMIT),
          url: Rails.application.routes.url_helpers.open_admin_notification_path(notification),
          icon: InstalledApp.new(Current.company).icon_path,
          tag: "notification-#{notification.id}",
          level: level,
          lang: locale.to_s,
          dir: locale.to_s == "ar" ? "rtl" : "ltr"
        }
      end
    end
  end
end
