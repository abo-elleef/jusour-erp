# frozen_string_literal: true

module Accounting
  # Every category of one side with what it came to over a period and over the
  # period it is compared with. Reads the same rows as the expenses and incomes
  # lists, so each figure opens exactly the entries it adds up.
  class CategoryFigures
    # What one category, or all of them, came to in both periods.
    Row = Struct.new(:category, :cents, :count, :previous_cents, :previous_count,
                     :share_pct, keyword_init: true) do
      def change_cents = cents - previous_cents

      # nil when there was nothing before: a new category has no % change.
      def change_pct = previous_cents.zero? ? nil : change_cents * 100.0 / previous_cents
    end

    def initialize(side:, range:, compare_range:, location_id: nil)
      @side = side
      @range = range
      @compare_range = compare_range
      @location_id = location_id.presence
    end

    def rows(categories)
      categories.map do |category|
        cents, count = current.fetch(category.id, [0, 0])
        previous_cents, previous_count = previous.fetch(category.id, [0, 0])
        Row.new(category: category, cents: cents, count: count,
                previous_cents: previous_cents, previous_count: previous_count,
                share_pct: share(cents))
      end
    end

    def self.total(rows)
      Row.new(cents: rows.sum(&:cents), count: rows.sum(&:count),
              previous_cents: rows.sum(&:previous_cents), previous_count: rows.sum(&:previous_count),
              share_pct: rows.sum(&:share_pct))
    end

    private

    def scope
      @location_id ? @side.movements.for_location(@location_id) : @side.movements.all
    end

    def current = @current ||= totals(@range)
    def previous = @previous ||= totals(@compare_range)

    def totals(range)
      scope.where(@side.date_column => range).group(@side.category_key)
           .pluck(@side.category_key, Arel.sql("SUM(amount_cents)"), Arel.sql("COUNT(*)"))
           .to_h { |id, cents, count| [id, [cents.to_i, count.to_i]] }
    end

    def share(cents)
      all = current.values.sum(&:first)
      all.zero? ? 0.0 : cents * 100.0 / all
    end
  end
end
