# frozen_string_literal: true

module DayReview
  # One area of the Day Review page (Sales, Cash & drawers, Vouchers, ...).
  #
  # A door answers three things for one business day:
  # - figures: the few numbers shown on its lobby row, the headline first (it is
  #   drawn large, the rest small beside it); aggregates only, no rows loaded,
  #   so the lobby stays cheap however busy the day was
  # - flags:   the exceptions it raises into "Needs attention"
  # - detail:  what its table shows once the admin opens it (paginated by the
  #   controller; only the opened door ever runs this)
  #
  # To add a door: subclass this, give it a KEY, a permission (and a feature
  # when the area is gated per business type), write
  # app/views/admin/accounting/day_review/doors/_<key>.html.erb, add it to
  # DayReview::DOORS in the position it should take, and add its labels under
  # accounting.day_review.doors.<key>.
  class Door
    # A number on the lobby row. kind: :money (cents), :signed_money (cents that
    # run over or short) or :count.
    Figure = Struct.new(:key, :value, :kind, keyword_init: true)

    # One line in "Needs attention". Opens this door with +filter+ applied.
    # cents is optional (a count of open drawers has no amount). Its place on
    # the page is set by DayReview::FLAG_GROUPS.
    Flag = Struct.new(:key, :door, :count, :cents, :filter, keyword_init: true)

    class << self
      attr_reader :key, :permission, :feature

      def visible_to?(user, company)
        return false unless Array(permission).all? { |key| user.can?(key) }

        feature.nil? || company.feature_enabled?(feature)
      end

      private

      def door(key:, permission:, feature: nil)
        @key = key
        @permission = permission
        @feature = feature
      end
    end

    attr_reader :date, :location_ids, :user

    # location_ids: the branches being looked at; nil means every branch.
    # user: who is looking, for doors a salesperson sees only their own part of.
    def initialize(date:, location_ids: nil, user: nil)
      @date = date.to_date
      @location_ids = location_ids
      @user = user
    end

    def key = self.class.key

    def figures = raise(NotImplementedError)

    def flags = []

    # Filters the door's table accepts (the first is the default).
    def filters = []

    # Rows for the opened door: a relation or array the controller paginates.
    def rows(filter:, sort: nil, direction: nil) = raise(NotImplementedError)

    # Totals for the table footer, over every row of +filter+ (not one page).
    def totals(filter:) = {}

    private

    def scope_to_branches(scope, column = :location_id)
      location_ids.nil? ? scope : scope.where(column => location_ids)
    end

    # The business day as a clock window (company start hour): when something
    # was *entered*, as opposed to the date typed on it.
    def entered_window
      @entered_window ||= BusinessDay.range(date)
    end

    # Documents entered during this business day but dated another day.
    # entered_sql: the column (or COALESCE) that says when it was entered.
    def back_dated(scope, date_column, entered_sql)
      scope.where("#{entered_sql} >= ? AND #{entered_sql} < ?", entered_window.begin, entered_window.end)
           .where.not(date_column => date)
    end

    # Cash a voucher dated this day applied to +types+ (PaymentAllocation
    # settles_type). Non-voided vouchers, backfilled included, matching the
    # Vouchers page.
    def allocated_cents(types)
      PaymentAllocation.joins("INNER JOIN vouchers ON vouchers.id = payment_allocations.payment_id")
        .where(payment_type: "Voucher", settles_type: types)
        .where(vouchers: { voucher_date: date, voided_at: nil })
        .sum("payment_allocations.amount_cents").to_i
    end

    def figure(key, value, kind = :count) = Figure.new(key: key, value: value, kind: kind)

    def flag(key, count, cents: nil, filter: nil)
      Flag.new(key: key, door: self.key, count: count, cents: cents, filter: filter)
    end
  end
end
