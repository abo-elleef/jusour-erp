# frozen_string_literal: true

module Accounting
  # Expense and income broken down by category over a date range: what each
  # category cost or earned, how much of the total it accounts for, and how it
  # moved over time.
  #
  # Read from the journal, so each figure is the account's own on the P&L.
  # Accounts with no category of their own (purchases, wages, interest) are rows
  # too. A credit on an expense account reduces it, as a debit does an income.
  class CategoryAnalysisService
    GRANULARITIES = %w[day week month].freeze
    KINDS = %w[both expense income].freeze

    # An expense or revenue account that has no category record behind it. Its
    # code stands in for the id, so the filter can name it.
    SystemCategory = Struct.new(:account_code, :name, keyword_init: true) do
      def id = account_code.to_s
    end

    ACCOUNT_TYPES = { expense: "expense", income: "revenue" }.freeze
    WAGES_CODES = ChartOfAccountsService::POOLED_WAGES_CODES

    Row = Struct.new(:category, :kind, :total_cents, :entry_count, :amounts,
                     :share_pct, :previous_cents, keyword_init: true) do
      def average_cents
        entry_count.zero? ? 0 : (total_cents.to_f / entry_count).round
      end

      def change_cents = total_cents - previous_cents.to_i

      # nil when there was nothing before: a new category has no % change.
      def change_pct = previous_cents.to_i.zero? ? nil : change_cents * 100.0 / previous_cents
    end

    Result = Struct.new(:rows, :periods, :period_labels, :period_bounds, :granularity,
                        :series, :expense_cents, :income_cents, :entry_count,
                        :categories, :previous_start, :previous_end, keyword_init: true) do
      def net_cents
        income_cents - expense_cents
      end

      # The expense categories that grew most against the previous period.
      def biggest_increases(limit = 3)
        rows.select { |row| row.kind == :expense && row.change_cents.positive? }.max_by(limit, &:change_cents)
      end
    end

    # location_id: one branch, or JournalEntry::COMPANY_WIDE for entries with no
    # branch; blank for all. category_ids: category ids, and account codes for
    # accounts without a category.
    def initialize(start_date:, end_date:, kind: nil, category_ids: nil, granularity: nil, location_id: nil)
      @location_id = location_id.presence
      @start_date = start_date
      @end_date = end_date
      @kind = KINDS.include?(kind.to_s) ? kind.to_s : "both"
      @category_ids = Array(category_ids).compact_blank.presence
      @granularity = GRANULARITIES.include?(granularity.to_s) ? granularity.to_s : default_granularity
    end

    def call
      rows = []
      rows.concat(build_rows(:expense)) if @kind != "income"
      rows.concat(build_rows(:income)) if @kind != "expense"

      expense_cents = rows.select { |row| row.kind == :expense }.sum(&:total_cents)
      income_cents = rows.select { |row| row.kind == :income }.sum(&:total_cents)
      # Share is of the side a category belongs to: a rent line is 30% of spend,
      # not 30% of "everything that moved", which would mean nothing.
      assign_shares!(rows, expense_cents, income_cents)

      Result.new(
        rows: rows.sort_by { |row| [row.kind == :expense ? 0 : 1, -row.total_cents] },
        periods: periods,
        period_labels: periods.map { |period| period_label(period) },
        period_bounds: periods.index_with { |period| period_bounds(period) },
        granularity: @granularity,
        series: build_series(rows),
        expense_cents: expense_cents,
        income_cents: income_cents,
        entry_count: rows.sum(&:entry_count),
        categories: available_categories,
        previous_start: previous_range.first,
        previous_end: previous_range.last
      )
    end

    private

    def build_rows(kind)
      # Aggregated in the database: a year of entries is far too many to load.
      grouped = Hash.new { |hash, key| hash[key] = { amounts: Hash.new(0), count: 0 } }
      account_lines(kind, @start_date..@end_date)
        .group(Arel.sql(CODE_SQL), "journal_entries.date")
        .pluck(Arel.sql(CODE_SQL), "journal_entries.date", Arel.sql(net_sql(kind)),
               Arel.sql("COUNT(DISTINCT journal_entry_lines.journal_entry_id)"))
        .each do |code, date, sum_cents, count|
          bucket = grouped[code]
          bucket[:amounts][period_for(date)] += sum_cents.to_i
          bucket[:count] += count.to_i
        end

      grouped.filter_map do |code, bucket|
        # Entries that cancelled each other out cost nothing.
        next if bucket[:amounts].values.all?(&:zero?)

        Row.new(
          category: category_for(kind, code),
          kind: kind,
          total_cents: bucket[:amounts].values.sum,
          entry_count: bucket[:count],
          amounts: bucket[:amounts],
          share_pct: 0,
          previous_cents: previous_totals(kind).fetch(code, 0)
        )
      end
    end

    # The same accounts over the period just before, for the change columns.
    def previous_totals(kind)
      @previous_totals ||= {}
      @previous_totals[kind] ||= account_lines(kind, previous_range)
        .group(Arel.sql(CODE_SQL)).pluck(Arel.sql(CODE_SQL), Arel.sql(net_sql(kind))).to_h.transform_values(&:to_i)
    end

    # Every payroll account reads as the one wages line the P&L shows.
    CODE_SQL = "CASE WHEN journal_entry_lines.account_code IN (#{WAGES_CODES.join(", ")}) " \
               "THEN #{ChartOfAccountsService::WAGES_SUMMARY_CODE} ELSE journal_entry_lines.account_code END".freeze

    def net_sql(kind)
      net = "SUM(journal_entry_lines.debit_cents) - SUM(journal_entry_lines.credit_cents)"
      kind == :expense ? net : "-(#{net})"
    end

    def account_lines(kind, dates = nil)
      scope = JournalEntryLine.joins(:journal_entry)
        .where(journal_entries: { company_id: Current.company.id })
        .where(account_type: ACCOUNT_TYPES.fetch(kind))
      return scope unless dates

      scope = scope.where(journal_entries: { date: dates })
      scope = scope.where("#{CODE_SQL} IN (?)", chosen_codes) if @category_ids
      if @location_id
        scope = scope.where(journal_entries: { location_id: @location_id == JournalEntry::COMPANY_WIDE ? nil : @location_id })
      end
      scope
    end

    def chosen_codes
      @chosen_codes ||= categories_by_code.values.flat_map(&:values)
        .select { |category| @category_ids.include?(category.id) }.map(&:account_code).presence || [0]
    end

    def category_for(kind, code)
      categories_by_code[kind].fetch(code)
    end

    # { expense: { code => category }, income: … }: the company's categories in
    # their configured order, then the accounts it posted to without one.
    def categories_by_code
      @categories_by_code ||= { expense: ExpenseCategory, income: IncomeCategory }.to_h do |kind, model|
        categories = model.ordered.index_by(&:account_code)
        names = account_lines(kind).where.not(account_code: categories.keys)
          .group(Arel.sql(CODE_SQL)).order(Arel.sql(CODE_SQL)).pluck(Arel.sql(CODE_SQL), Arel.sql("MAX(account_name)"))
        names.each { |code, name| categories[code] = SystemCategory.new(account_code: code, name: system_name(code, name)) }
        [kind, categories]
      end
    end

    # Named in the reader's language where the app owns the account.
    def system_name(code, posted_name)
      return I18n.t("accounting.journal_entries.accounts.wages_and_salaries") if code == ChartOfAccountsService::WAGES_SUMMARY_CODE

      SystemAccount::REGISTRY[code]&.account_name || posted_name
    end

    def previous_range
      @previous_range ||= ComparePeriod.just_before(@start_date, @end_date)
    end

    def assign_shares!(rows, expense_cents, income_cents)
      rows.each do |row|
        side_total = row.kind == :expense ? expense_cents : income_cents
        row.share_pct = side_total.zero? ? 0.0 : ((row.total_cents * 100.0) / side_total).round(1)
      end
    end

    # Chart values are in currency units, not cents — the axis is read as money.
    def build_series(rows)
      rows
        .sort_by { |row| -row.total_cents }
        .map do |row|
          {
            row: row,
            key: "#{row.kind}-#{row.category.id}",
            total_cents: row.total_cents,
            data: periods.index_with { |period| (row.amounts[period] || 0) / 100.0 }
          }
        end
    end

    # Every category that could be filtered on, whether or not it has entries in
    # the current range — otherwise the filter can only ever narrow.
    def available_categories
      {
        expense: @kind == "income" ? [] : categories_by_code[:expense].values,
        income: @kind == "expense" ? [] : categories_by_code[:income].values
      }
    end

    def periods
      @periods ||= begin
        list = []
        cursor = period_for(@start_date)
        last = period_for(@end_date)
        while cursor <= last
          list << cursor
          cursor = advance(cursor)
        end
        list
      end
    end

    # The window a bucket actually covers, clamped to the report's own range.
    # Without the clamp a drill-down on the first or last bucket would list
    # entries from outside the analysed range, and the total on screen would not
    # match the rows it opened.
    def period_bounds(period)
      finish = case @granularity
               when "week" then period.end_of_week
               when "month" then period.end_of_month
               else period
               end

      [[period, @start_date].max, [finish, @end_date].min]
    end

    def period_for(date)
      case @granularity
      when "week" then date.beginning_of_week
      when "month" then date.beginning_of_month
      else date
      end
    end

    def advance(period)
      case @granularity
      when "week" then period + 1.week
      when "month" then period + 1.month
      else period + 1.day
      end
    end

    def period_label(period)
      case @granularity
      when "month" then I18n.l(period, format: "%B %Y")
      when "week" then week_label(period)
      else I18n.l(period, format: "%a %d %b")
      end
    end

    # Weeks run Saturday to Friday, set app-wide by config.beginning_of_week so
    # payroll, the overtime check and every weekly report agree. The label spells
    # out both ends: a lone start date leaves the reader guessing where it stops.
    def week_label(period)
      finish = period.end_of_week
      start_format = period.month == finish.month ? "%d" : "%d %b"
      "#{I18n.l(period, format: start_format)} – #{I18n.l(finish, format: "%d %b")}"
    end

    # A day-by-day line over a year is unreadable; pick a bucket that fits the
    # range unless the accountant asked for a specific one.
    def default_granularity
      days = (@end_date - @start_date).to_i
      return "day" if days <= 45
      return "week" if days <= 400

      "month"
    end
  end
end
