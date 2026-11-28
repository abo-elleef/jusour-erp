# frozen_string_literal: true

module Accounting
  # The noon email about the business day that just ended, to a company's
  # active owners, super managers and managers who have not turned it off.
  # Each reader sees only the branches they can access; a company (or a
  # reader's branches) with no sale and no drawer that day gets nothing.
  #
  # enqueue_due is what the scheduler calls. It can run as often as you like
  # (every 10 minutes, hourly): a company is queued once its local clock has
  # passed SEND_HOUR, and companies.day_summary_sent_on makes sure each day is
  # queued once, even if two runs overlap.
  class DaySummaryJob < ApplicationJob
    queue_as :mailers

    SEND_HOUR = 12
    ROLES = %w[owner super_manager manager].freeze

    def self.enqueue_due(now: Time.current, force: false)
      Company.where(active: true).find_each.count do |company|
        next false unless company.feature_enabled?(:menu)

        local = now.in_time_zone(company.timezone)
        next false unless force || local.hour >= SEND_HOUR

        # Noon is long after any branch's day start, so yesterday's business
        # day is over everywhere.
        date = local.to_date - 1
        claimed = Company.where(id: company.id)
                         .where("day_summary_sent_on IS NULL OR day_summary_sent_on < ?", date)
                         .update_all(day_summary_sent_on: date)
        next false unless force || claimed == 1

        perform_later(company.id, date.iso8601)
        true
      end
    end

    def perform(company_id, date)
      company = Company.find(company_id)
      with_company(company) do
        Time.use_zone(company.timezone) do
          I18n.with_locale(company.locale) { deliver(company, Date.parse(date)) }
        end
      end
    end

    private

    def deliver(company, date)
      results = {}
      recipients(company).find_each do |user|
        branch_ids = user.all_locations? ? nil : user.location_ids.sort
        # Limited to branches but given none: nothing they may see.
        next if branch_ids && branch_ids.empty?

        result = results[branch_ids] ||= DaySummaryService.call(date: date, location_ids: branch_ids)
        next unless result.anything?

        DaySummaryMailer.daily(user, result, limited: !branch_ids.nil?).deliver_now
      end
    end

    def recipients(company)
      User.where(company: company, role: ROLES, active: true, day_summary_email: true).where.not(email: [nil, ""])
    end
  end
end
