# frozen_string_literal: true

module DayReview
  module Doors
    # Stock movements a person decided on this day: count corrections and
    # manual adjustments, waste, transfers, production runs and stock takes.
    # Movements use the stock ledger's own business day
    # (StockAdjustment.on_business_days: a stock take's correction counts on
    # the take's day even when it finished after midnight), and are valued at
    # the cost each movement recorded, as the valued Adjustments report does.
    class Inventory < Door
      door key: "inventory", permission: %w[inventory:view inventory:view_costs]

      CORRECTION_TYPES = ::Inventory::Reports::AdjustmentsService::DEFAULT_TYPES
      WASTE_TYPES = %w[waste_spoilage waste_prep waste_overproduction].freeze
      MANUAL_TYPES = %w[manual_add manual_remove].freeze
      # A movement's value carries the sign of its quantity, whatever the sign of
      # the cost it recorded: the Adjustments report counts a removal as a
      # deficit by its size even when bad data gave it a negative unit cost.
      VALUE_SQL = "(SIGN(stock_adjustments.quantity_delta) * ABS(#{::Inventory::Reports::Ledger::VALUE_SQL}))"

      def figures
        # Shortage and surplus apart: their net can look small on a bad count.
        [
          figure(:count_shortage, -deficits.sum(Arel.sql(VALUE_SQL)).to_i, :money),
          figure(:count_surplus, surpluses.sum(Arel.sql(VALUE_SQL)).to_i, :money),
          figure(:waste, -movements(WASTE_TYPES).sum(Arel.sql(VALUE_SQL)).to_i, :money),
          figure(:transfers, transfers.count),
          (figure(:production_runs, runs.where(reversed_at: nil).count) if manufacturing?)
        ].compact
      end

      def flags
        manual = movements(MANUAL_TYPES)
        closed_short = branch_transfers.where(closed_short_at: entered_window)
        list = [
          flag(:count_deficits, deficits.count, cents: -deficits.sum(Arel.sql(VALUE_SQL)).to_i, filter: "corrections"),
          flag(:manual_adjustments, manual.count, filter: "corrections"),
          flag(:transfers_closed_short, closed_short.count, filter: "transfers")
        ]
        list << flag(:reversed_runs, branch_runs.where(reversed_at: entered_window).count, filter: "manufacturing") if manufacturing?
        list.select { |f| f.count.positive? }
      end

      def filters
        %w[corrections waste transfers] + (manufacturing? ? %w[manufacturing] : []) + %w[stock_takes]
      end

      def rows(filter:, sort: nil, direction: nil)
        dir = direction == "asc" ? "ASC" : "DESC"
        case filter
        when "waste", "corrections"
          order = sort == "amount" ? "ABS(#{VALUE_SQL})" : "stock_adjustments.created_at"
          movements(filter == "waste" ? WASTE_TYPES : CORRECTION_TYPES)
            .select("stock_adjustments.*", "#{VALUE_SQL} AS value_cents")
            .preload(:ingredient, :location, :user)
            .reorder(Arel.sql("#{order} #{dir}"), Arel.sql("stock_adjustments.id"))
        when "transfers"
          transfers.preload(:from_location, :to_location, :requested_by).reorder(created_at: dir.downcase)
        when "manufacturing"
          runs.preload(:manufacturing_template, :location, :user).reorder(created_at: dir.downcase)
        else
          stock_takes.preload(:location, :user).reorder(created_at: dir.downcase)
        end
      end

      def totals(filter:)
        case filter
        when "waste" then { cents: movements(WASTE_TYPES).sum(Arel.sql(VALUE_SQL)).to_i }
        when "corrections" then { cents: movements(CORRECTION_TYPES).sum(Arel.sql(VALUE_SQL)).to_i }
        else {}
        end
      end

      private

      def manufacturing? = Current.company&.feature_enabled?(:manufacturing)

      # The ledger's business-day test runs a subquery per row, so the
      # created_at range (indexed) narrows the rows first: a stock take that
      # ended after midnight is the only row written outside its calendar day.
      def movements(types)
        scope = StockAdjustment.for_current_company
          .where(adjustment_type: types)
          .where(created_at: (date - 1).beginning_of_day..(date + 2).end_of_day)
          .on_business_days(date, date)
        scope_to_branches(scope, "stock_adjustments.location_id")
      end

      def deficits = movements(CORRECTION_TYPES).where("stock_adjustments.quantity_delta < 0")
      def surpluses = movements(CORRECTION_TYPES).where("stock_adjustments.quantity_delta > 0")

      def branch_transfers
        scope = StockTransfer.where.not(status: %w[draft cancelled])
        return scope if location_ids.nil?

        scope.leaving_from(location_ids).or(scope.where(to_location_id: location_ids))
      end

      def transfers = branch_transfers.where(transferred_on: date)
      def branch_runs = scope_to_branches(ManufacturingRun.all)
      def runs = branch_runs.where(occurred_on: date)
      def stock_takes = scope_to_branches(StockTake.where(business_date: date).where.not(status: "cancelled"))
    end
  end
end
