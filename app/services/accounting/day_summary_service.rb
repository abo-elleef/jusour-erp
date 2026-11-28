# frozen_string_literal: true

module Accounting
  # One business day at a glance, for the noon email to owners and managers
  # (DaySummaryMailer): the headline numbers against yesterday and the same day
  # last week, each branch, each drawer and how it closed, the best cashier, the
  # voids and refunds, the top categories and items, the items that moved most,
  # the payment mix and the busiest hour.
  #
  # Nothing here is a new definition: sales come from SalesReportService and
  # cashiers / voids from SalesPerformanceService, so every figure matches the
  # report page the email links to.
  #
  # location_ids: the branches the reader may see; nil means every branch.
  class DaySummaryService
    TOP = 5
    MOVERS = 3
    # An item has to move by at least this many units against last week to be
    # called a mover, so one extra sandwich is not news.
    MOVER_MIN_UNITS = 3

    Period = Struct.new(:date, :net_cents, :orders, :avg_ticket_cents, keyword_init: true)
    BranchRow = Struct.new(:location, :net_cents, :orders, :last_week_net_cents, keyword_init: true)
    DrawerRow = Struct.new(:session, keyword_init: true) do
      def location = session.location
      def cashier = session.user
      def opened_at = session.created_at
      def closed_at = session.open? ? nil : session.closed_time
      def open? = session.open?
      # nil until the cash is counted.
      def variance_cents = session.open? ? nil : session.variance_cents

      def outcome
        return "open" if open?
        return "uncounted" if variance_cents.nil?
        return "balanced" if variance_cents.zero?

        variance_cents.positive? ? "over" : "short"
      end
    end
    Mover = Struct.new(:name, :units, :last_week_units, keyword_init: true) do
      def change = units - last_week_units
    end

    Result = Struct.new(
      :date, :today, :yesterday, :last_week, :branches, :drawers, :cashiers,
      :voids, :refunds, :categories, :top_items, :rising, :falling,
      :payments, :busiest_hour, :open_orders,
      keyword_init: true
    ) do
      def anything? = today.orders.positive? || drawers.any?
      def best_cashier = cashiers.first
      def short_drawers = drawers.select { |d| d.outcome == "short" }
      def over_drawers = drawers.select { |d| d.outcome == "over" }
      def open_drawers = drawers.select(&:open?)
    end

    def self.call(date:, location_ids: nil)
      new(date: date, location_ids: location_ids).call
    end

    def initialize(date:, location_ids: nil)
      @date = date.to_date
      @location_ids = location_ids&.map(&:to_s)
    end

    def call
      report = SalesReportService.new(@date, @date, location_id: @location_ids).call
      performance = SalesPerformanceService.new(@date, @date, location_id: @location_ids)
      last_week_items = SalesReportService.new(@date - 7, @date - 7, location_id: @location_ids).call[:by_item]
      exceptions = performance.exceptions_summary
      rising, falling = movers(report[:by_item], last_week_items)

      Result.new(
        date: @date,
        today: period(@date, report[:summary]),
        yesterday: period(@date - 1),
        last_week: period(@date - 7),
        branches: branches,
        drawers: drawers,
        cashiers: performance.by_cashier.select { |c| c.orders.positive? },
        voids: exceptions[:void],
        refunds: exceptions[:refund],
        categories: report[:by_category].select { |c| c[:net_cents].positive? }.first(TOP),
        top_items: report[:by_item].sort_by { |i| -i[:net_cents] }.first(TOP),
        rising: rising,
        falling: falling,
        payments: report[:by_payment_method].select { |_, cents| cents.positive? }.sort_by { |_, cents| -cents },
        busiest_hour: busiest_hour(report[:hourly_distribution]),
        open_orders: open_orders
      )
    end

    private

    def period(date, summary = nil)
      summary ||= SalesReportService.new(date, date, location_id: @location_ids).summary
      Period.new(date: date, net_cents: summary[:net_sales_cents], orders: summary[:order_count],
                 avg_ticket_cents: summary[:average_ticket_cents])
    end

    # Net sales per branch (the Sales performance definition, subtotal minus
    # discounts), next to the same weekday last week.
    def branches
      net = ->(date) { orders_on(date).group(:location_id).sum(Arel.sql(RevenueCalculator::ORDER_NET_SALES)) }
      today = net.call(@date)
      last_week = net.call(@date - 7)
      counts = orders_on(@date).group(:location_id).count

      Location.where(id: today.keys | last_week.keys).ordered.map do |location|
        BranchRow.new(location: location, net_cents: today[location.id].to_i, orders: counts[location.id].to_i,
                      last_week_net_cents: last_week[location.id].to_i)
      end.sort_by { |row| -row.net_cents }
    end

    def orders_on(date)
      SalesReportService.orders_scope(date, date, location_id: @location_ids)
    end

    def drawers
      scope = CashDrawerSession.where(session_date: @date).includes(:user, :location).order(:created_at)
      scope = scope.where(location_id: @location_ids) if @location_ids
      scope.map { |session| DrawerRow.new(session: session) }
    end

    # Items ranked by how many more (or fewer) units sold than on the same
    # weekday last week. Matched by item key, so two items sharing a name stay
    # apart.
    def movers(today_items, last_week_items)
      before = last_week_items.index_by { |i| i[:item_key] }
      now = today_items.index_by { |i| i[:item_key] }
      rows = (before.keys | now.keys).map do |key|
        item = now[key] || before[key]
        Mover.new(name: item[:name], units: now.dig(key, :units_sold).to_i, last_week_units: before.dig(key, :units_sold).to_i)
      end
      moved = rows.select { |r| r.change.abs >= MOVER_MIN_UNITS }
      [moved.select { |r| r.change.positive? }.sort_by { |r| -r.change }.first(MOVERS),
       moved.select { |r| r.change.negative? }.sort_by(&:change).first(MOVERS)]
    end

    def busiest_hour(hours)
      hour, figures = hours.max_by { |_, f| f[:sales_cents] }
      return if figures.nil? || figures[:sales_cents].zero?

      { hour: hour, orders: figures[:count], sales_cents: figures[:sales_cents] }
    end

    # Orders placed that day and still not completed (and not voided): left for
    # someone to finish, so not in any of the sales figures above.
    def open_orders
      scope = Order.where(status: SalesReportService::OPEN_STATUSES).on_date(@date)
      scope = scope.where(location_id: @location_ids) if @location_ids
      scope.count
    end
  end
end
