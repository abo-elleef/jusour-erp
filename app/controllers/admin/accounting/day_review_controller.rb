# frozen_string_literal: true

module Admin
  module Accounting
    # Day Review: one business day across the company (see DayReview). One URL
    # serves three things, picked by the requesting Turbo frame, so every link
    # stays bookmarkable and an opened door never moves the page:
    #
    # - full page:      header, date and branch pickers, and a lazy doors frame
    # - DOORS_FRAME:    "Needs attention" and the door rows (aggregates only)
    # - DETAIL_FRAME:   the opened door's table (paginated, filtered, sorted)
    class DayReviewController < BaseController
      DOORS_FRAME = "day_review_doors"
      DETAIL_FRAME = "day_review_detail"
      PER_PAGE = 50

      def index
        @date = parse_date
        @locations = allowed_locations
        @location = @locations.find_by(id: params[:location_id]) if params[:location_id].present?
        @doors = DayReview.doors_for(current_user, Current.company)
                          .map { |door| door.new(date: @date, location_ids: location_ids, user: current_user) }
        @open_door = @doors.find { |door| door.key == params[:door] }

        case turbo_frame_request_id
        when DOORS_FRAME
          @flags = @doors.flat_map(&:flags)
          render partial: "doors"
        when DETAIL_FRAME
          raise ActionController::RoutingError, "Not Found" if @open_door.nil?

          load_detail
          render partial: "detail"
        end
      end

      private

      # Yesterday by default: the page is read the morning after.
      def parse_date
        Date.iso8601(params[:date].to_s)
      rescue Date::Error
        BusinessDay.today - 1
      end

      # The branches this user may look at (as the noon summary email does).
      def allowed_locations
        scope = Location.branches.ordered
        current_user.all_locations? ? scope : scope.where(id: current_user.location_ids)
      end

      # nil = every branch (an unrestricted user with no branch picked).
      def location_ids
        return [@location.id] if @location
        return nil if current_user.all_locations?

        @locations.pluck(:id)
      end

      def load_detail
        @filter = @open_door.filters.include?(params[:filter]) ? params[:filter] : @open_door.filters.first
        @sort = params[:sort].presence
        @direction = params[:dir] == "asc" ? "asc" : (params[:dir] == "desc" ? "desc" : nil)
        rows = @open_door.rows(filter: @filter, sort: @sort, direction: @direction)
        # A door may hand back a short, already-capped Array (e.g. back-dated
        # documents of two kinds merged); that shows on one page.
        if rows.is_a?(Array)
          @rows = rows
        else
          @pagy, @rows = pagy(:offset, rows, limit: PER_PAGE)
        end
        @totals = @open_door.totals(filter: @filter)
      end
    end
  end
end
