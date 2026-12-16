# frozen_string_literal: true

module Customers
  # The morning customer follow-up reminder: ONE notification per rep, saying
  # how many of their customers are due today or overdue, and opening their
  # customer list with both follow-up switches on
  # (?due_today=1&due_overdue=1). One per customer would bury
  # a rep with hundreds of customers; the list is the work queue.
  #
  # Run daily by `leads:notify_follow_ups`, next to the lead reminders.
  # Idempotent per rep per Cairo day. Only where the distribution sales area
  # exists (Sales::OwnershipScope.applies_to?).
  class FollowUpNotifier
    MESSAGE_KEY = "customer_follow_ups_due"

    def self.call(company, today: Date.current)
      new(company, today).call
    end

    def initialize(company, today)
      @company = company
      @today = today
    end

    # Returns the number of notifications created.
    def call
      previous = Current.company
      Current.company = @company
      return 0 unless ::Sales::OwnershipScope.applies_to?(@company)

      already = already_notified_user_ids
      due = ::Customer.kept.where(next_follow_up_at: ..@today).where.not(assigned_user_id: nil)
      totals = due.group(:assigned_user_id).count
      overdue = due.where(next_follow_up_at: ...@today).group(:assigned_user_id).count

      count = 0
      ::User.where(id: totals.keys).find_each do |user|
        next if !user.active? || already.include?(user.id)

        notify(user, totals[user.id], overdue[user.id].to_i)
        count += 1
      end
      count
    ensure
      Current.company = previous
    end

    private

    def notify(user, total, overdue)
      ::Notification.create!(
        recipient: user, company: @company, notification_type: "sales",
        params: { message_key: MESSAGE_KEY,
                  message_params: { count: total, overdue_count: overdue },
                  path: Rails.application.routes.url_helpers.admin_customers_path(due_today: 1, due_overdue: 1,
                    sort: "next_follow_up_at", dir: "asc") }.deep_stringify_keys
      )
    end

    def already_notified_user_ids
      ::Notification.where(created_at: @today.in_time_zone.all_day)
        .where("params->>'message_key' = ?", MESSAGE_KEY)
        .pluck(:recipient_id).to_set
    end
  end
end
