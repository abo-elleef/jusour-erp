# frozen_string_literal: true

module Accounting
  # How visits to the public menu turn into online orders (see MenuVisit), by the
  # business day the visit started on.
  #
  # Counts are visits, not orders: two orders sent in one visit are one visit that
  # reached "sent". Visits while online ordering was closed could never order, so
  # they are counted apart (`closed`) and left out of every other number.
  #
  # A person is the phone number a browser last ordered with, or the browser itself
  # while it has never ordered. A visit is "repeat" when that person has an earlier
  # visit to any of the company's branches, also before the date range.
  class MenuFunnelReportService
    STEPS = (MenuVisit::STEPS + %w[accepted]).freeze
    GROUPS = { "day" => "business_date", "source" => "source", "location" => "location_id" }.freeze
    SORTS = (%w[name visitors new repeat closed] + STEPS).freeze

    # counts: visits that reached each step, in STEPS order.
    Row = Struct.new(:key, :name, :counts, :new_counts, :visitors, :closed, keyword_init: true) do
      def count(step) = counts[STEPS.index(step)]
      def new_count(step) = new_counts[STEPS.index(step)]
      def repeat_count(step) = count(step) - new_count(step)
      def visits = counts.first
      def rate(step) = visits.zero? ? 0.0 : 100.0 * count(step) / visits

      # Share of the step before that went on; nil for the first step.
      def rate_from_previous(step)
        index = STEPS.index(step)
        return if index.zero?

        counts[index - 1].zero? ? 0.0 : 100.0 * counts[index] / counts[index - 1]
      end
    end

    def initialize(start_date, end_date, location_id: nil, source: nil)
      @range = start_date..end_date
      @location_id = location_id
      @source = source
    end

    # [rows, totals]; the totals' visitors are not the sum of the rows', since one
    # person can come on two days.
    def rows(group:, sort: "name", direction: "desc")
      column = GROUPS.fetch(group)
      tallies = select_rows(<<~SQL.squish)
        SELECT #{column} AS key, ordering_open, repeat, reached, COUNT(*) AS visits
        FROM visits GROUP BY 1, 2, 3, 4
      SQL
      people = select_rows(<<~SQL.squish).to_h { |row| [row["key"], row["people"]] }
        SELECT #{column} AS key, COUNT(DISTINCT person) AS people FROM visits WHERE ordering_open GROUP BY 1
      SQL
      all_people = select_rows("SELECT COUNT(DISTINCT person) AS people FROM visits WHERE ordering_open").first["people"]

      names = group == "location" ? Location.where(id: tallies.map { |t| t["key"] }.uniq).pluck(:id, :name).to_h : {}
      rows = tallies.group_by { |t| t["key"] }.map do |key, part|
        name = group == "source" ? I18n.t("accounting.menu_funnels.sources.#{key}") : names.fetch(key, key)
        build_row(part, key: key, name: name, visitors: people[key].to_i)
      end
      [sorted(rows, sort, direction), build_row(tallies, key: nil, name: nil, visitors: all_people)]
    end

    private

    def build_row(tallies, **attrs)
      open, closed = tallies.partition { |t| t["ordering_open"] }
      Row.new(**attrs, counts: reached_counts(open), new_counts: reached_counts(open.reject { |t| t["repeat"] }),
                       closed: closed.sum { |t| t["visits"] })
    end

    # Reaching a step counts for every step before it.
    def reached_counts(tallies)
      STEPS.each_index.map { |rank| tallies.sum { |t| t["reached"] >= rank ? t["visits"] : 0 } }
    end

    def sorted(rows, sort, direction)
      value = case sort
              when "name" then ->(row) { row.name.to_s }
              when "visitors", "closed" then ->(row) { row.public_send(sort) }
              when "new" then ->(row) { row.new_count("menu") }
              when "repeat" then ->(row) { row.repeat_count("menu") }
              else ->(row) { row.count(sort) }
              end
      rows = rows.sort_by { |row| [value.call(row), row.name.to_s] }
      direction == "asc" ? rows : rows.reverse
    end

    def select_rows(sql)
      result = MenuVisit.connection.select_all("WITH #{visits_cte} #{sql}", "Menu funnel")
      result.cast_values.map { |values| result.columns.zip(Array(values)).to_h }
    end

    # One row per visit in the range with the person, whether they came before, and
    # the furthest step (accepted is read from the visit's order requests).
    def visits_cte
      scope = MenuVisit.where(business_date: @range)
      scope = scope.where(location_id: @location_id) if @location_id
      scope = scope.where(source: @source) if @source
      company = MenuVisit.connection.quote(Current.company.id)
      <<~SQL.squish
        phones AS (
          SELECT DISTINCT ON (v.visitor_id) v.visitor_id, r.phone
          FROM online_order_requests r JOIN menu_visits v ON v.id = r.menu_visit_id
          WHERE v.company_id = #{company}
          ORDER BY v.visitor_id, r.created_at DESC
        ),
        firsts AS (
          SELECT COALESCE(p.phone, v.visitor_id) AS person, MIN(v.started_at) AS first_at
          FROM menu_visits v LEFT JOIN phones p ON p.visitor_id = v.visitor_id
          WHERE v.company_id = #{company}
          GROUP BY 1
        ),
        visits AS (
          SELECT v.business_date, v.source, v.location_id, v.ordering_open, f.person,
                 v.started_at > f.first_at AS repeat,
                 CASE WHEN EXISTS (SELECT 1 FROM online_order_requests r
                                   WHERE r.menu_visit_id = v.id AND r.status = 'accepted')
                      THEN #{STEPS.index('accepted')} ELSE v.furthest_step END AS reached
          FROM (#{scope.to_sql}) v
          LEFT JOIN phones p ON p.visitor_id = v.visitor_id
          JOIN firsts f ON f.person = COALESCE(p.phone, v.visitor_id)
        )
      SQL
    end
  end
end
