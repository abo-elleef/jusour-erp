# frozen_string_literal: true

module DayReview
  module Doors
    # Contacts reps logged with customers and leads (call, WhatsApp, email,
    # meeting, note), read through Sales::ActivitiesReport so the numbers and who
    # may see them match the Sales > Activities page: calendar days, and a rep
    # without sales:see_all gets only their own customers and leads. Customers
    # have no branch, so like vouchers this door ignores the branch filter.
    class Activities < Door
      door key: "activities", permission: "leads:view"

      SORTS = { "time" => "occurred_at", "rep" => "rep", "subject" => "subject", "follow_up" => "next_follow_up_on" }.freeze

      def self.visible_to?(user, company)
        ::Sales::OwnershipScope.applies_to?(company) && super
      end

      def figures
        customers = report("customers")
        list = [figure(:customers_reached, customers.reached_count)]
        contacts = customers.count
        if leads?
          contacts += report("leads").count
          list << figure(:leads_reached, report("leads").reached_count)
        end
        [figure(:contacts, contacts)] + list
      end

      def filters = leads? ? %w[customers leads] : %w[customers]

      def rows(filter:, sort: nil, direction: nil)
        report(filter, sort: SORTS[sort], direction: direction).rows
      end

      private

      def leads? = Current.company&.feature_enabled?(:leads)

      def report(kind, sort: nil, direction: nil)
        ::Sales::ActivitiesReport.new(user: user, kind: kind, from: date, to: date, sort: sort, direction: direction)
      end
    end
  end
end
