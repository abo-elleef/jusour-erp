# frozen_string_literal: true

module Orders
  # Turns "what the customer or cashier asked for" (an item or combo id, choice ids,
  # a count, a note) into a priced line, using only prices from the database.
  #
  # Shared by the POS cart (Orders::AddLineService) and the public self-order quote
  # (Orders::QuoteService), so the two can never price the same line differently.
  #
  # Choices that don't belong to the item are always dropped. With strict: true it also
  # refuses a line whose required groups are empty, whose single-choice group has
  # more than one pick, or whose multi-select group goes over its max_selections — the public menu has no cashier to catch that. The POS modal
  # already enforces both in the browser, so the POS runs non-strict.
  class ResolveLine
    class Invalid < StandardError
      attr_reader :code

      def initialize(code, message = nil)
        @code = code
        super(message || code.to_s)
      end
    end

    # quantities: { modifier_id => pieces } for split-group choices; every
    # other choice counts once.
    Line = Struct.new(
      :menu_item, :combo, :modifiers, :quantity, :notes,
      :unit_price_cents, :promo, :quantities, :cheapest_free, keyword_init: true
    ) do
      def modifier_ids = modifiers.map(&:id).sort
      def quantity_for(modifier) = (quantities || {}).fetch(modifier.id, 1)
      # What makes two lines the same line: the same choices with the same counts.
      def choice_key = modifiers.map { |m| [m.id, quantity_for(m)] }.sort
      def modifier_total_cents = modifiers.sum { |m| m.price_adjustment_cents * quantity_for(m) }
      def line_total_cents = (unit_price_cents + modifier_total_cents) * quantity
      def promo_discount_cents = promo && promo.discount_cents.positive? ? promo.discount_cents * quantity : 0
      # cheapest_free is set by Orders::QuoteService, which sees the whole cart.
      def discount_cents = promo_discount_cents + (cheapest_free&.amount_cents || 0)
      def name = menu_item&.name || combo&.name
    end

    MAX_QUANTITY = 99

    def self.call(...)
      new(...).call
    end

    def initialize(location:, menu_item_id: nil, combo_id: nil, modifier_ids: [], quantity: 1, notes: nil,
                   strict: false, promo_finder: nil, channel: nil, split_quantities: {})
      @location = location
      @menu_item_id = menu_item_id.presence
      @combo_id = combo_id.presence
      # Split-group counts typed on the register ({ option id => pieces }); an
      # option with no pieces is not chosen.
      @split_quantities = (split_quantities.respond_to?(:to_unsafe_h) ? split_quantities.to_unsafe_h : split_quantities.to_h)
        .to_h { |id, n| [id.to_s, n.to_s.tr("٠١٢٣٤٥٦٧٨٩", "0123456789").to_i] }.select { |_, n| n.positive? }
      @modifier_ids = (Array(modifier_ids).map(&:to_s) + @split_quantities.keys).reject(&:blank?).uniq
      @quantity = quantity.to_i
      @notes = notes.to_s.strip.presence
      @strict = strict
      # :public refuses items whose category is on the POS only (Category#menu_visibility).
      # The POS passes nothing: a cashier may still ring up anything enabled at the branch.
      @channel = channel
      @promo_finder = promo_finder || Menus::ActivePromo.new(location: location)
    end

    def call
      @quantity = 1 unless @quantity.positive?
      raise Invalid, :bad_quantity if @strict && @quantity > MAX_QUANTITY

      @combo_id ? resolve_combo : resolve_menu_item
    end

    private

    def resolve_combo
      combo = Combo.available_at_location(@location).find_by(id: @combo_id)
      raise Invalid, :unavailable if combo.nil?

      Line.new(combo: combo, modifiers: [], quantity: @quantity, notes: @notes,
               unit_price_cents: combo.price_cents, promo: nil)
    end

    def resolve_menu_item
      menu_item = MenuItem.includes(:category, :location_menu_items, menu_item_modifier_groups: :modifier_group)
                          .find_by(id: @menu_item_id)
      raise Invalid, :unavailable if menu_item.nil? || !menu_item.available_at_location?(@location)
      raise Invalid, :unavailable if @channel && !menu_item.category.shown_on?(@channel)

      modifiers = allowed_modifiers(menu_item)
      check_groups!(menu_item, modifiers) if @strict
      quantities = split_quantities_for(menu_item, modifiers)

      Line.new(
        menu_item: menu_item,
        modifiers: modifiers,
        quantity: @quantity,
        notes: @notes,
        unit_price_cents: menu_item.price_cents_at(@location),
        promo: @promo_finder.for_item(menu_item, modifier_ids: modifiers.map(&:id)),
        quantities: quantities
      )
    end

    def allowed_modifiers(menu_item)
      return [] if @modifier_ids.empty?

      modifiers = Modifier.where(id: @modifier_ids, modifier_group_id: menu_item.modifier_group_ids).to_a
      # An option switched off since the screen was loaded. The public menu (and the
      # call center, and accepting an online request) refuses the line rather than
      # quietly charging for something else; the POS just leaves it off.
      raise Invalid, :unavailable if @strict && modifiers.any? { |mod| !mod.active? }

      modifiers.select(&:active?)
    end

    # Pieces per chosen option of each split group, which must add up to the
    # item's piece count — always, not only in strict mode, since stock is
    # deducted from these numbers. A screen that only knows "pick one" (the
    # offline register, an older online order) sends a single option with no
    # count: it gets every piece, so a split never deducts too few.
    def split_quantities_for(menu_item, modifiers)
      menu_item.menu_item_modifier_groups.select(&:split?).each_with_object({}) do |link, quantities|
        picks = modifiers.select { |m| m.modifier_group_id == link.modifier_group_id }
        next if picks.empty?

        counts = picks.to_h { |m| [m.id, @split_quantities[m.id.to_s]] }
        if picks.size == 1 && counts.values.first.nil?
          counts[picks.first.id] = link.split_count
        end
        raise Invalid.new(:split_count, link.modifier_group.name) unless counts.values.all? && counts.values.sum == link.split_count

        quantities.merge!(counts)
      end
    end

    def check_groups!(menu_item, modifiers)
      picked_by_group = modifiers.group_by(&:modifier_group_id)
      menu_item.menu_item_modifier_groups.map(&:modifier_group).each do |group|
        picks = picked_by_group.fetch(group.id, [])
        # A required group with every option switched off is hidden, so it can't be required.
        raise Invalid.new(:required_choice, group.name) if group.required && picks.empty? && group.modifiers.active.exists?
        raise Invalid.new(:single_choice, group.name) if !group.multi_select && !group.split && picks.size > 1
        raise Invalid.new(:too_many_choices, group.name) if group.max_selections && picks.size > group.max_selections
      end
    end
  end
end
