# frozen_string_literal: true

module Accounting
  # Sends one company's weekly Menu trends email to its active owners who have
  # not turned it off. Runs in the company's time zone and language, for the
  # week that just ended. A company with no item sold that week gets nothing:
  # there is nothing to say.
  #
  # enqueue_due is what the daily scheduler calls: it queues every company with
  # the menu feature whose week starts today in its own time zone, so running
  # it once a day sends each company one email a week.
  class MenuTrendsDigestJob < ApplicationJob
    queue_as :mailers

    def self.enqueue_due(now: Time.current, force: false)
      Company.where(active: true).find_each.count do |company|
        next false unless company.feature_enabled?(:menu)

        today = now.in_time_zone(company.timezone).to_date
        next false unless force || today == today.beginning_of_week

        perform_later(company.id)
        true
      end
    end

    def perform(company_id)
      company = Company.find(company_id)
      with_company(company) do
        Time.use_zone(company.timezone) do
          I18n.with_locale(company.locale) { deliver(company) }
        end
      end
    end

    private

    def deliver(company)
      result = MenuItemTrendsService.new(period: "week").call
      return if result.rows.none? { |row| row.units.positive? }

      User.where(company: company, role: "owner", active: true, menu_trends_digest: true)
          .where.not(email: "").find_each do |user|
        MenuTrendsMailer.weekly_digest(user, result).deliver_now
      end
    end
  end
end
