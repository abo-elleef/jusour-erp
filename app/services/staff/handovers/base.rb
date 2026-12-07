# frozen_string_literal: true

module Staff
  module Handovers
    # One kind of work a retiring staff member hands to their successor
    # (Staff::Retirement). To hand over something new, add a subclass and list
    # it in Staff::Retirement::HANDOVERS — the retire page, the record of what
    # moved and the successor's notification all pick it up from there.
    #
    # A subclass defines:
    #   KEY             — stored in StaffRetirement#handed_over; never rename.
    #   #scope          — what this person holds now (only live work, not history).
    #   #move!(record, to:, by:) — hand one record over, leaving the usual
    #                     timeline entry. Must not fail on a record that an older
    #                     row would no longer pass validation for: a retirement
    #                     either moves everything or nothing.
    #   #path(helpers)  — optional list page showing these records.
    class Base
      attr_reader :user, :reason

      # reason: :retirement (they left) or :handover (moved off someone who is
      # only deactivated, Staff::Handover) — it picks the timeline wording.
      def initialize(user, reason: :retirement)
        @user = user
        @reason = reason
      end

      def key = self.class::KEY

      def label = I18n.t("staff.retirement.handovers.#{key}.label")

      def hint = I18n.t("staff.retirement.handovers.#{key}.hint")

      def count
        @count ||= scope.count
      end

      def path(_helpers) = nil

      # Moves every record and returns how many moved.
      def transfer!(to:, by:)
        moved = 0
        scope.find_each do |record|
          move!(record, to: to, by: by)
          moved += 1
        end
        moved
      end

      def scope
        raise NotImplementedError
      end

      def move!(_record, to:, by:)
        raise NotImplementedError
      end
    end
  end
end
