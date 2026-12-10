# frozen_string_literal: true

module Admin
  class NotificationsController < BaseController
    # Whitelisted sort keys mapped to their SQL expressions. message_key lives in
    # the jsonb `params` column, so it's sorted/filtered via a ->> extraction.
    SORT_COLUMNS = {
      "time"   => "notifications.created_at",
      "type"   => "notifications.notification_type",
      "alert"  => "notifications.params ->> 'message_key'",
      "status" => "notifications.read_at"
    }.freeze

    def index
      return redirect_to root_path, alert: t("flash.access_denied") unless current_user.admin_access?

      base = current_user.notifications
      @unread_count = base.unread.count
      @done_today = done_today_count

      # Distinct alert keys actually present, for the Alert filter dropdown.
      @alert_keys = base
        .where("notifications.params ->> 'message_key' IS NOT NULL")
        .distinct
        .pluck(Arel.sql("notifications.params ->> 'message_key'"))
        .compact.sort

      @type   = params[:type].presence_in(%w[inventory accounting sales])
      # Unread is the default view; picking "All" sends status= (blank) on purpose.
      @status = params.key?(:status) ? params[:status].presence_in(%w[unread read]) : "unread"
      @alert  = params[:alert].presence_in(@alert_keys)
      @from   = parse_date(params[:from])
      @to     = parse_date(params[:to])
      @sort   = params[:sort].presence_in(SORT_COLUMNS.keys) || "time"
      @dir    = params[:dir] == "asc" ? "asc" : "desc"
      @filtered = @type || @status != "unread" || @alert || @from || @to

      scope = base
      scope = scope.where(notification_type: @type) if @type
      scope = scope.unread if @status == "unread"
      scope = scope.where.not(read_at: nil) if @status == "read"
      scope = scope.where("notifications.params ->> 'message_key' = ?", @alert) if @alert
      scope = scope.where(created_at: @from.beginning_of_day..) if @from
      scope = scope.where(created_at: ..@to.end_of_day) if @to

      order_sql = Arel.sql("#{SORT_COLUMNS[@sort]} #{@dir} NULLS LAST, notifications.created_at DESC")
      @pagy, @notifications = pagy(:offset, scope.order(order_sql), limit: 50)
      @invoice_customer_names = invoice_customer_names(@notifications)
    end

    def mark_read
      toggle_done(done: true)
    end

    # The green tick on a done row: back to unread, e.g. to come back to it later.
    def mark_unread
      toggle_done(done: false)
    end

    def mark_all_read
      return redirect_to root_path, alert: t("flash.access_denied") unless current_user.admin_access?

      current_user.notifications.unread.update_all(read_at: Time.current)
      Notification.refresh_badge_for(current_user)
      redirect_to admin_notifications_path, notice: t("flash.notification.all_read")
    end

    # "Open" on a live popup or a row link on the list: marks it read on the way
    # to its page. The notification is the user's own, so no admin check here —
    # the page it leads to does its own authorization.
    def open
      notification = current_user.notifications.find(params[:id])
      notification.mark_as_read! if notification.unread?
      redirect_to notification.target_path
    end

    # The bell count as a turbo stream. A tab fetches it when its live
    # connection comes back, to catch up on anything pushed while it was away.
    def badge
      render turbo_stream: turbo_stream.replace(
        ::Notifications::Broadcast::BADGE_ID,
        partial: "admin/notifications/bell_badge",
        locals: { count: current_user.notifications.unread.count }
      )
    end

    private

    # { invoice_id => customer name } for the invoice notifications on this page,
    # so each row can say whose invoice it is without a query per row.
    def invoice_customer_names(notifications)
      ids = notifications.filter_map do |n|
        n.params["customer_invoice_id"] || n.params.dig("message_params", "customer_invoice_id")
      end.map(&:to_s).uniq
      return {} if ids.empty?

      CustomerInvoice.where(id: ids).includes(:customer)
                     .to_h { |inv| [inv.id.to_s, inv.customer&.display_name] }
    end

    # The circle / tick on a row: flip it in place and update today's progress.
    # The row flashes, and leaves the list when it no longer fits the view
    # (done on Unread, undone on Done) — notification_done_controller.js.
    def toggle_done(done:)
      return redirect_to root_path, alert: t("flash.access_denied") unless current_user.admin_access?

      notification = current_user.notifications.find(params[:id])
      if done
        notification.mark_as_read! if notification.unread?
      elsif !notification.unread?
        notification.update!(read_at: nil)
      end

      respond_to do |format|
        format.turbo_stream do
          view = params[:view].presence_in(%w[unread read])
          render turbo_stream: [
            turbo_stream.replace(notification, partial: "admin/notifications/row",
                                 locals: { notification: notification, view: view, just_toggled: true,
                                           customer_names: invoice_customer_names([notification]) }),
            turbo_stream.replace("notifications-progress", partial: "admin/notifications/progress",
                                 locals: { done_today: done_today_count, left: current_user.notifications.unread.count })
          ]
        end
        format.html { redirect_back_or_to admin_notifications_path }
      end
    end

    # Marked read today (calendar day), for the to-do progress bar.
    def done_today_count
      current_user.notifications.where(read_at: Time.current.all_day).count
    end

    def parse_date(raw)
      return if raw.blank?

      Date.parse(raw.to_s)
    rescue ArgumentError
      nil
    end
  end
end
