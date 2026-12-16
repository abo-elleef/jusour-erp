# frozen_string_literal: true

module DayReview
  module Doors
    # Cash drawers of the day: who opened which drawer, how each closed, and
    # what was over or short. A drawer belongs to the branch business day it
    # was opened on (cash_drawer_sessions.session_date), the same day the
    # noon summary email and the drawer pages use.
    class Cash < Door
      door key: "cash", permission: "accounting:day_close", feature: :menu

      FILTERS = %w[all short over open].freeze
      SORTS = { "time" => "cash_drawer_sessions.created_at", "variance" => "cash_drawer_sessions.variance_cents" }.freeze

      def figures
        closed = sessions.where.not(status: "open")
        [
          figure(:variance, closed.sum(:variance_cents).to_i, :signed_money),
          figure(:drawers, sessions.count),
          figure(:expected, closed.sum(:expected_cash_cents).to_i, :money),
          figure(:counted, closed.sum(:counted_cash_cents).to_i, :money)
        ]
      end

      def flags
        short = rows(filter: "short")
        over = rows(filter: "over")
        [
          flag(:short_drawers, short.count, cents: short.sum(:variance_cents).to_i.abs, filter: "short"),
          flag(:over_drawers, over.count, cents: over.sum(:variance_cents).to_i, filter: "over"),
          flag(:open_drawers, rows(filter: "open").count, filter: "open")
        ].select { |f| f.count.positive? }
      end

      def filters = FILTERS

      def rows(filter:, sort: nil, direction: nil)
        scope = case filter
                when "short" then sessions.where.not(status: "open").where("cash_drawer_sessions.variance_cents < 0")
                when "over" then sessions.where.not(status: "open").where("cash_drawer_sessions.variance_cents > 0")
                when "open" then sessions.where(status: "open")
                else sessions
                end
        dir = direction == "desc" ? "DESC" : "ASC"
        scope.reorder(Arel.sql("#{SORTS.fetch(sort, SORTS['time'])} #{dir} NULLS LAST"), Arel.sql("cash_drawer_sessions.id"))
      end

      # Each row as the summary email's DrawerRow, so "over / short /
      # uncounted / open" reads the same everywhere.
      def present(session) = ::Accounting::DaySummaryService::DrawerRow.new(session: session)

      def totals(filter:)
        closed = rows(filter: filter).where.not(status: "open")
        {
          expected_cents: closed.sum(:expected_cash_cents).to_i,
          counted_cents: closed.sum(:counted_cash_cents).to_i,
          variance_cents: closed.sum(:variance_cents).to_i
        }
      end

      private

      def sessions
        scope_to_branches(CashDrawerSession.where(session_date: date)).includes(:user, :location)
      end
    end
  end
end
