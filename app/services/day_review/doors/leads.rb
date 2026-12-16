# frozen_string_literal: true

module DayReview
  module Doors
    # What happened to the sales pipeline on this calendar day: leads added,
    # moved between stages, converted to customers and lost. Same visibility as
    # the Leads page (Sales::OwnershipScope plus the user's branches). A lead
    # reopened since no longer counts as lost or converted.
    class Leads < Door
      door key: "leads", permission: "leads:view", feature: :leads

      FILTERS = %w[created stage_changes converted lost].freeze

      def figures
        [
          figure(:created, created.count),
          figure(:stage_changes, stage_changes.count),
          figure(:converted, converted.count),
          figure(:lost, lost.count)
        ]
      end

      def flags
        [flag(:leads_lost, lost.count, filter: "lost")].select { |f| f.count.positive? }
      end

      def filters = FILTERS

      def rows(filter:, sort: nil, direction: nil)
        dir = direction == "asc" ? :asc : :desc
        case filter
        when "stage_changes" then stage_changes.includes(:user, :lead).order(occurred_at: dir, id: :asc)
        when "converted" then list(converted, :converted_at, dir)
        when "lost" then list(lost, :lost_at, dir)
        else list(created, :created_at, dir)
        end
      end

      private

      def day = date.in_time_zone.all_day
      def leads = scope_to_branches(::Sales::OwnershipScope.for(user).leads)
      def created = leads.where(created_at: day)
      def converted = leads.where(stage: "converted", converted_at: day)
      def lost = leads.where(stage: "lost", lost_at: day)

      def stage_changes
        LeadActivity.where(activity_type: "stage_change", occurred_at: day, lead_id: leads.select(:id))
      end

      def list(scope, column, dir)
        scope.includes(:assigned_user, :created_by, :customer).order(column => dir, id: :asc)
      end
    end
  end
end
