# frozen_string_literal: true

module Inventory
  # Rows for a printable physical count sheet at one location, scoped to a vendor,
  # an ingredient category, or an open stock take.
  #
  # The row set deliberately mirrors what a stock take seeds
  # (StockTakesController#seed_stock_take_items): active ingredients that have an
  # IngredientLocation at this location. If the two diverge, counts written on
  # paper won't line up with the take they get typed into.
  #
  # A vendor sheet lists the ingredients that vendor is the main vendor of, like
  # its page, its purchase request and a stock take started for it.
  #
  # +with_stock_only+ drops lines whose on-hand is exactly zero, the same rule a
  # take started with "Only items with stock" uses. Negative balances stay.
  class CountSheet
    Row = Struct.new(:ingredient, :link, :suppliers, :expected_quantity, keyword_init: true) do
      # The vendor's own name for the item — what is actually printed on the box.
      # Only meaningful on a vendor-scoped sheet, where there is one link.
      def vendor_product_name
        link&.vendor_product_name.presence
      end

      def vendor_sku
        link&.vendor_sku.presence
      end

      # For a sheet spanning vendors: whose box is this. Joined rather than reduced
      # to one "primary" vendor — nothing is summed here, so there is no reason to
      # force a partition the way the valuation report has to.
      def supplier_names
        Array(suppliers).map(&:name).compact_blank.uniq.sort.join(" / ").presence
      end
    end

    GROUPINGS = %w[category vendor none].freeze

    # +group_by+ applies to a stock take's sheet only, and matches the toggle on
    # the take's own page: "category" (default), "vendor" or "none".
    def initialize(location:, supplier: nil, category: nil, stock_take: nil, with_stock_only: false, group_by: "category")
      @group_by = GROUPINGS.include?(group_by.to_s) ? group_by.to_s : "category"
      @location = location
      @with_stock_only = with_stock_only
      @category = category
      @stock_take = stock_take
      # A take scoped to a vendor prints that vendor's own product names, exactly
      # as the vendor sheet does.
      @supplier = supplier || stock_take&.supplier
    end

    # => [[group_label, [Row, ...]], ...]
    #
    # A vendor sheet groups by category, since that is roughly how the store is
    # laid out and the counter should walk it once. A category sheet is already one
    # group, so its rows come back alphabetically under the category name.
    def call
      return [] if @location.blank?
      return [] if @supplier.blank? && @category.blank? && @stock_take.blank?

      rows = @stock_take ? stock_take_rows : build_rows
      return [] if rows.empty?

      # A category sheet is already one group; everything else spans categories and
      # is grouped so the counter walks the store once.
      return [[@category.name, by_name(rows)]] if @category && @stock_take.blank?

      case @stock_take ? @group_by : "category"
      when "vendor" then group_by_vendor(rows)
      # One untitled group: the sheet prints a single table without a header.
      when "none" then [[nil, by_name(rows)]]
      else group_by_category(rows)
      end
    end

    private

    def build_rows
      links_by_ingredient = supplier_links.select { |_, link| link.preferred? }
      scope = IngredientLocation
        .where(location_id: @location.id)
        .includes(ingredient: [:ingredient_category, :unit_ref, :count_unit_ref, { ingredient_units: :unit_ref, supplier_ingredients: :supplier }])

      scope = scope.where(ingredient_id: links_by_ingredient.keys) if @supplier
      scope = scope.where(ingredient_id: category_ingredient_ids) if @category
      scope = scope.where.not(quantity_on_hand: 0) if @with_stock_only

      scope.select { |il| il.ingredient&.active? && il.ingredient.stocked? }.map do |il|
        Row.new(
          ingredient: il.ingredient,
          link: links_by_ingredient[il.ingredient_id],
          suppliers: il.ingredient.supplier_ingredients.map(&:supplier),
          expected_quantity: il.quantity_on_hand
        )
      end
    end

    # The take's own items, not a fresh read of the location. The sheet must list
    # exactly what will be typed back in, and expected_quantity is the snapshot
    # taken when the count started — re-reading on-hand here would print a balance
    # the take never had. Ingredients deactivated mid-count stay on the paper for
    # the same reason.
    def stock_take_rows
      links_by_ingredient = supplier_links

      @stock_take.stock_take_items
        .includes(ingredient: [:ingredient_category, :unit_ref, :count_unit_ref, { ingredient_units: :unit_ref, supplier_ingredients: :supplier }])
        .map do |item|
          Row.new(
            ingredient: item.ingredient,
            link: links_by_ingredient[item.ingredient_id],
            suppliers: item.ingredient.supplier_ingredients.map(&:supplier),
            expected_quantity: item.expected_quantity
          )
        end
    end

    # Every link, not only the main ones: an open take keeps the items it was
    # started with, and this vendor's names for them, if a main vendor changes.
    def supplier_links
      return {} if @supplier.blank?

      @supplier.supplier_ingredients.index_by(&:ingredient_id)
    end

    def category_ingredient_ids
      Ingredient.where(ingredient_category_id: @category.id).select(:id)
    end

    # Categories by position then name, ingredients alphabetically inside each.
    def group_by_category(rows)
      rows
        .group_by { |row| row.ingredient.ingredient_category }
        .sort_by { |category, _| IngredientCategory.grouping_sort_key(category) }
        .map { |category, group| [category&.name.presence || I18n.t("inventory.stock_transfers.uncategorized"), by_name(group)] }
    end

    # The same vendor rule the stock take page groups by: the only link, else the
    # main vendor, else "multiple vendors"; no link at all is "no vendor".
    # Groups alphabetically, as that page does.
    def group_by_vendor(rows)
      rows
        .group_by { |row| vendor_label(row.ingredient) }
        .sort_by { |label, _| label.to_s.downcase }
        .map { |label, group| [label, by_name(group)] }
    end

    def vendor_label(ingredient)
      links = ingredient.supplier_ingredients
      return I18n.t("inventory.reports.valuation.no_vendor") if links.empty?
      return links.first.supplier.name if links.size == 1

      preferred = links.select(&:preferred)
      return preferred.first.supplier.name if preferred.size == 1

      I18n.t("inventory.reports.valuation.multiple_vendors")
    end

    def by_name(rows)
      rows.sort_by { |row| row.ingredient.name.to_s.downcase }
    end
  end
end
