# frozen_string_literal: true

module Orders
  # Everything the offline register needs to keep selling with no internet: the
  # branch's menu with modifiers and live promo prices, the tax rates, which
  # printer takes which ticket, and where the print agent is.
  #
  # The browser keeps this in IndexedDB and refreshes it every time the POS is
  # online, so what it holds is at most a few minutes behind. Nothing here is a
  # secret the cashier's page does not already carry (the agent token is already
  # embedded in every POS page).
  class OfflineSnapshotService
    def self.call(user:, location:, workstation:, csrf_token:)
      new(user: user, location: location, workstation: workstation, csrf_token: csrf_token).call
    end

    def initialize(user:, location:, workstation:, csrf_token:)
      @user = user
      @location = location
      @workstation = workstation
      @csrf_token = csrf_token
    end

    def call
      {
        version: 1,
        generated_at: Time.current.iso8601,
        csrf_token: @csrf_token,
        user: { id: @user.id, name: @user.name },
        location: @location && { id: @location.id, name: @location.name, table_count: @location.table_count,
                                  free_table_on_payment: @location.free_table_on_payment,
                                  pickup_customer_mode: @location.pickup_customer_mode,
                                  table_customer_mode: @location.table_customer_mode },
        busy_tables: busy_tables,
        workstation: @workstation && { id: @workstation.id, name: @workstation.name, code: register_code },
        drawer_session_id: drawer_session&.id,
        company: { receipt_name: @user.company.receipt_name(location: @location) },
        agent: agent,
        print: print_settings,
        menu: menu,
        cheapest_free_offers: cheapest_free_offers,
        tax_rates: tax_rates,
        printers: printers,
        staff_meal: staff_meal,
        # Menu > Upsell, decided in the browser by utils/upsell.js like online.
        upsell_rules: (UpsellSettings.current.enabled?(:pos) ? UpsellRule.pos_payload(@location) : []),
        upsell_max_shown: UpsellSettings.current.max_shown
      }
    end

    private

    # Staff meals need someone to charge and a treasury to pay from; without
    # either the online register hides the option, so the offline one does too.
    def staff_meal
      treasury = Treasury.default_treasury
      return unless treasury

      staff = User.active.order(:name).map { |user| { id: user.id, name: user.name } }
      return if staff.empty?

      { treasury_name: treasury.name, staff: staff }
    end

    # A letter per register at the branch (A, B, C, ... then AA, AB, ...) so
    # offline order numbers from two registers never read the same in the
    # kitchen. Ordered by creation, inactive ones included, so a register keeps
    # its letter when another is added or switched off.
    def register_code
      ids = Workstation.where(location_id: @workstation.location_id).order(:created_at, :id).pluck(:id)
      index = ids.index(@workstation.id) || 0
      code = +""
      loop do
        code.prepend(("A".ord + (index % 26)).chr)
        index = (index / 26) - 1
        break if index.negative?
      end
      code
    end

    # Tables holding an order as of this snapshot (Order.holding_tables, so a paid
    # order has already let its table go where the branch frees tables on payment),
    # so the offline register can warn before seating one. Only as fresh as the last snapshot, and blind to what
    # other registers do offline, so the register warns rather than blocks.
    def busy_tables
      # label is ready to show ("#12", or "Draft" before the order is placed and
      # numbered); number stays for a register still running an older script.
      Order.busy_tables(@location).transform_values do |order|
        { id: order.id, number: order.order_number, label: order.display_reference }
      end
    end

    def drawer_session
      return @drawer_session if defined?(@drawer_session)

      @drawer_session = @user.open_cash_drawer_session(location: @location)
    end

    def agent
      {
        url: Printing::Config.agent_url,
        token: Printing::Config.agent_token,
        client_routing: Printing::Config.client_routing?
      }
    end

    def print_settings
      {
        rtl: Printing::Escpos::Charset.resolve[:rtl] ? true : false,
        footer: Printing::Config.receipt_footer_text.presence || I18n.t("printing.receipt.thank_you")
      }
    end

    def menu
      result = Menus::ForLocation.call(location: @location, channel: :pos)

      {
        categories: result.categories.map { |category| { id: category.id, name: category.name } },
        items: result.menu_items.map do |item|
          item_json(item, result.promos_by_item_id[item.id], promo_finder.all_for_item(item))
        end,
        combos: result.combos.includes(:combo_items).map { |combo| combo_json(combo) }
      }
    end

    # "Take 3, cheapest free" (utils/cheapest_free.js). Offers starting within a day
    # go too, with their times, so an outage that crosses the start or the end of
    # one still charges the right price.
    def cheapest_free_offers
      now = Time.current
      CheapestFreeOffer.active.for_location(@location).where("ends_at >= ? AND starts_at <= ?", now, now + 1.day)
                       .ordered.map do |offer|
        { id: offer.id, name: offer.name, set_size: offer.set_size, discount_percent: offer.discount_percent,
          category_ids: offer.category_ids,
          excluded_menu_item_ids: offer.excluded_menu_item_ids,
          starts_at: offer.starts_at.iso8601, ends_at: offer.ends_at.iso8601 }
      end
    end

    def promo_finder
      @promo_finder ||= Menus::ActivePromo.new(location: @location)
    end

    # `promo` is the one shown on the card; `promos` lists every live promo in
    # Menus::ActivePromo's priority order, and the register applies the first
    # whose choice (modifier_id) is on the line, or that has none.
    def item_json(item, promo, promos)
      {
        id: item.id,
        name: item.name,
        # Printed under the name on offline station/pick tickets (TicketItemsTable).
        kitchen_details: item.kitchen_details,
        category_id: item.category_id,
        price_cents: item.price_cents_at(@location),
        tax_category: item.tax_category.presence || "food",
        promo: promo && promo_json(promo),
        promos: promos.map { |row| promo_json(row) },
        # A split group carries this meal's piece count (4 hot + 8 cold of 12).
        modifier_groups: item.orderable_modifier_groups.map { |group| group_json(group, split_counts(item)[group.id]) }
      }
    end

    def promo_json(row)
      {
        id: row.promo.id,
        label: row.label,
        modifier_id: row.modifier_id,
        modifier_name: row.modifier_name,
        list_price_cents: row.list_price_cents,
        promo_price_cents: row.promo_price_cents,
        discount_cents: row.discount_cents
      }
    end

    def split_counts(item)
      item.menu_item_modifier_groups.select(&:split?).to_h { |link| [link.modifier_group_id, link.split_count] }
    end

    def group_json(group, split_count = nil)
      {
        id: group.id,
        name: group.name,
        required: group.required ? true : false,
        multi_select: group.multi_select ? true : false,
        max_selections: group.max_selections,
        split_count: split_count,
        modifiers: group.available_modifiers.map do |modifier|
          { id: modifier.id, name: modifier.name, price_adjustment_cents: modifier.price_adjustment_cents }
        end
      }
    end

    def combo_json(combo)
      {
        id: combo.id,
        name: combo.name,
        price_cents: combo.price_cents,
        # Shown under Offers on the register, so its lines sort first (sortCartLines).
        highlighted: combo.highlighted_now?,
        menu_item_ids: combo.combo_items.map(&:menu_item_id)
      }
    end

    # Rates travel as exact decimal strings: the browser does the arithmetic in
    # integers, so a rate like 0.145 never passes through a float.
    def tax_rates
      TaxRate.active.map { |rate| { tax_category: rate.tax_category, rate: rate.rate.to_d.to_s("F") } }
    end

    def printers
      return { receipt: nil, expo: nil, stations: [] } if @location.blank?

      {
        receipt: printer_json(receipt_printer),
        expo: printer_json(Printer.default_for("expo", location: @location)),
        stations: Printer.production_stations.for_location(@location).includes(:printer_menu_items).map { |p| printer_json(p) }
      }
    end

    def receipt_printer
      from_workstation = @workstation&.receipt_printer
      return from_workstation if from_workstation&.active?

      Printer.default_for("receipt", location: @location)
    end

    def printer_json(printer)
      return if printer.blank?

      {
        id: printer.id,
        name: printer.name,
        type: printer.printer_type,
        station: printer.station.presence || printer.name,
        connection: printer.connection_type,
        host: printer.host,
        port: printer.port || Printing::Drivers::Network::DEFAULT_PORT,
        paper_width: printer.paper_width,
        menu_item_ids: printer.printer_menu_items.map(&:menu_item_id)
      }
    end
  end
end
