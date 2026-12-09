# frozen_string_literal: true

module Accounting
  # How the POS upsell popup does: every suggestion shown (UpsellEvent), whether
  # the cashier added it, and what it added to sales, for a date range and branch.
  #
  # Reads the same orders as the Sales report (SalesReportService.orders_scope:
  # completed, plus open when asked, by business date — never voided, cancelled
  # or draft), so a suggestion shown on an order that was later voided or never
  # placed doesn't count.
  #
  # Two ways to group:
  #   "suggestion" — by the suggested item and choice (not by rule: a deleted rule
  #                  keeps its history, and two rules suggesting the same thing
  #                  read as one line);
  #   "cashier"    — by the user who saw the popup.
  # Added sales is the price recorded when the suggestion was added.
  class UpsellReportService
    GROUPS = %w[suggestion cashier].freeze
    # The order's source: the register (online or offline), the call-center
    # screen, or the customer on the online menu.
    CHANNELS = { "pos" => %w[pos offline], "call_center" => %w[call_center], "online" => %w[online] }.freeze
    SORTS = %w[name shown added rate sales].freeze

    Row = Struct.new(:key, :menu_item, :modifier, :user, :shown, :added, :sales_cents, :orders, keyword_init: true) do
      def rate = shown.zero? ? 0.0 : (100.0 * added / shown)
      def name = (menu_item ? [menu_item.name, modifier&.name].compact.join(" – ") : user&.name).to_s
      def customer? = menu_item.nil? && user.nil? # online: the customer saw the popup
    end

    def initialize(start_date, end_date, location_id: nil, include_open: false, channel: nil)
      @start_date = start_date
      @end_date = end_date
      @location_id = location_id
      @include_open = include_open
      @channel = channel if CHANNELS.key?(channel)
    end

    def orders
      scope = SalesReportService.orders_scope(@start_date, @end_date, include_open: @include_open, location_id: @location_id)
      @channel ? scope.where(source: CHANNELS[@channel]) : scope
    end

    def events
      UpsellEvent.where(order_id: orders.select(:id))
    end

    # [rows, totals]. Totals' orders = orders that saw the popup, out of
    # total_orders (every order in range), for the "offered on" share.
    def rows(group: "suggestion", sort: "sales", direction: "desc")
      group = GROUPS.include?(group) ? group : "suggestion"
      keys = group == "cashier" ? %i[user_id] : %i[menu_item_id modifier_id]
      stats = events.group(*keys).pluck(
        *keys,
        Arel.sql("COUNT(*)"),
        Arel.sql("COUNT(upsell_events.accepted_at)"),
        Arel.sql("COALESCE(SUM(upsell_events.price_cents) FILTER (WHERE upsell_events.accepted_at IS NOT NULL), 0)"),
        Arel.sql("COUNT(DISTINCT upsell_events.order_id)")
      )

      rows = group == "cashier" ? cashier_rows(stats) : suggestion_rows(stats)
      totals = Row.new(key: :total, shown: rows.sum(&:shown), added: rows.sum(&:added),
                       sales_cents: rows.sum(&:sales_cents), orders: events.distinct.count(:order_id))
      [sorted(rows, sort, direction), totals]
    end

    def total_orders = orders.count

    private

    def suggestion_rows(stats)
      items = MenuItem.where(id: stats.map(&:first)).index_by(&:id)
      modifiers = Modifier.where(id: stats.map { |s| s[1] }.compact).index_by(&:id)
      stats.map do |item_id, modifier_id, shown, added, sales, order_count|
        Row.new(key: [item_id, modifier_id], menu_item: items[item_id], modifier: modifiers[modifier_id],
                shown: shown.to_i, added: added.to_i, sales_cents: sales.to_i, orders: order_count.to_i)
      end
    end

    def cashier_rows(stats)
      users = User.where(id: stats.map(&:first).compact).index_by(&:id)
      stats.map do |user_id, shown, added, sales, order_count|
        Row.new(key: user_id, user: users[user_id],
                shown: shown.to_i, added: added.to_i, sales_cents: sales.to_i, orders: order_count.to_i)
      end
    end

    def sorted(rows, sort, direction)
      sort = SORTS.include?(sort) ? sort : "sales"
      key = lambda do |r|
        case sort
        when "name" then r.name.downcase
        when "shown" then r.shown
        when "added" then r.added
        when "rate" then r.rate
        when "sales" then r.sales_cents
        end
      end
      sign = direction == "asc" ? 1 : -1
      # Ties always read A→Z, whichever way the column is sorted.
      rows.sort do |a, b|
        cmp = (key.call(a) <=> key.call(b)) * sign
        cmp.zero? ? a.name.downcase <=> b.name.downcase : cmp
      end
    end
  end
end
