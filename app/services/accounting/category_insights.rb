# frozen_string_literal: true

module Accounting
  # One category in detail: a period beside the one it is compared with, split
  # by branch, and its last twelve months.
  class CategoryInsights
    MONTHS = 12

    Totals = Struct.new(:cents, :count, :largest_cents, :side_cents, keyword_init: true) do
      def average_cents = count.zero? ? 0 : (cents.to_f / count).round
      def share_pct = side_cents.zero? ? 0.0 : cents * 100.0 / side_cents
    end
    BranchRow = Struct.new(:location, :cents, :previous_cents, keyword_init: true) do
      def change_cents = cents - previous_cents
      def change_pct = previous_cents.zero? ? nil : change_cents * 100.0 / previous_cents
    end
    Month = Struct.new(:date, :cents, :count, :by_branch, :previous_cents, :budget_cents, keyword_init: true) do
      def change_cents = cents - previous_cents
      def change_pct = previous_cents.zero? ? nil : change_cents * 100.0 / previous_cents
    end

    attr_reader :side, :category

    def initialize(category:, range:, compare_range:, location_id: nil)
      @category = category
      @side = CategorySide.of(category.class)
      @range = range
      @compare_range = compare_range
      @location_id = location_id.presence
    end

    def current = @current ||= totals(@range)
    def previous = @previous ||= totals(@compare_range)

    # The entries behind the period's figures.
    def entries = scope.where(@side.date_column => @range)

    # Branches with something in either period, the biggest first; a nil
    # location is what belongs to the whole company.
    def branches
      @branches ||= begin
        now = entries.group(:location_id).sum(:amount_cents)
        before = scope.where(@side.date_column => @compare_range).group(:location_id).sum(:amount_cents)
        (now.keys | before.keys).map { |id|
          BranchRow.new(location: locations[id], cents: now[id].to_i, previous_cents: before[id].to_i)
        }.sort_by { |row| [-row.cents, -row.previous_cents] }
      end
    end

    # Oldest first, ending with the period's last month. One month more is read
    # so the first one shown has something to be compared with.
    def months
      @months ||= begin
        first = @range.last.beginning_of_month << MONTHS
        dates = (0..MONTHS).map { |n| first >> n }
        grouped = monthly_sums(first)
        budgets = budgets_from(first)
        rows = dates.map do |date|
          sums = grouped.fetch(date, {})
          Month.new(date: date, cents: sums.values.sum(&:first), count: sums.values.sum(&:last),
                    by_branch: sums.transform_values(&:first), budget_cents: budgets[date])
        end
        rows.each_cons(2) { |before, row| row.previous_cents = before.cents }
        rows.drop(1)
      end
    end

    # A normal month: finished months only, and none from before the category
    # was first used, or a new one would look cheaper than it is.
    def monthly_average_cents
      first = scope.minimum(@side.date_column)
      full = months.select { |m| first && m.date >= first.beginning_of_month && m.date.end_of_month < Date.current }
      full.empty? ? nil : (full.sum(&:cents).to_f / full.size).round
    end

    # One chart series per branch, so a month's bar is stacked by branch.
    def branch_series
      ids = months.flat_map { |m| m.by_branch.keys }.uniq
      ids.sort_by { |id| -months.sum { |m| m.by_branch[id].to_i } }
         .map { |id| [locations[id], months.map { |m| [m.date, m.by_branch[id].to_i / 100.0] }] }
    end

    private

    def all_movements
      @location_id ? @side.movements.for_location(@location_id) : @side.movements.all
    end

    def scope = all_movements.where(@side.category_key => @category.id)

    def totals(range)
      cents, count, largest = scope.where(@side.date_column => range)
        .pick(Arel.sql("SUM(amount_cents)"), Arel.sql("COUNT(*)"), Arel.sql("MAX(amount_cents)"))
      Totals.new(cents: cents.to_i, count: count.to_i, largest_cents: largest.to_i,
                 side_cents: all_movements.where(@side.date_column => range).sum(:amount_cents).to_i)
    end

    # { month => { location_id => [cents, count] } }
    def monthly_sums(from)
      month = Arel.sql("DATE_TRUNC('month', #{@side.date_column})::date")
      scope.where(@side.date_column => from..@range.last.end_of_month).group(month, :location_id)
           .pluck(month, :location_id, Arel.sql("SUM(amount_cents)"), Arel.sql("COUNT(*)"))
           .each_with_object({}) { |(date, id, cents, count), all| (all[date] ||= {})[id] = [cents.to_i, count.to_i] }
    end

    # Budgets are set for the whole company, so they say nothing about one branch.
    def budgets_from(from)
      return {} if !@side.expense? || @location_id

      @category.budgets.where(year: from.year..).to_h { |b| [Date.new(b.year, b.month, 1), b.amount_cents] }
    end

    def locations = @locations ||= Location.all.index_by(&:id)
  end
end
