# frozen_string_literal: true

module Admin
  module Inventory
    class StockTakesController < BaseController
      SORT_COLUMNS = %w[category name counted unit variance expected expected_value counted_value variance_value].freeze

      before_action :set_stock_take, only: %i[show update complete cancel count_sheet]

      def index
        authorize_inventory_index!(StockTake)
        @total_count = StockTake.count
        @in_progress_count = StockTake.active.count
        @completed_count = StockTake.where(status: "completed").count
        @stock_takes = StockTake.includes(:user, :location, :supplier, :stock_take_items).recent.limit(30)
      end

      def new
        authorize_inventory!(:create)
        @stock_locations = Location.active.central_kitchens.ordered.to_a + Location.active.branches.ordered.to_a
        @locations_in_progress = StockTake.active.pluck(:location_id)
        @suppliers = Supplier.active.order(:name)
        @picker_ingredients = picker_ingredients(@stock_locations)
      end

      def show
        authorize_inventory!(:show)
        @sort = SORT_COLUMNS.include?(params[:sort].to_s) ? params[:sort].to_s : "category"
        @direction = params[:dir].to_s == "desc" ? "desc" : "asc"
        @group_by = %w[category vendor].include?(params[:group_by].to_s) ? params[:group_by].to_s : "none"
        @items = @stock_take.stock_take_items
          .includes(ingredient: [:ingredient_category, :ingredient_units, { supplier_ingredients: :supplier }])
          .joins(ingredient: :ingredient_category)
          .to_a
        @unit_costs = ::Inventory::LocationUnitCost.map_for(
          ingredients: @items.map(&:ingredient),
          location: @stock_take.location
        )
        @items = sort_items(@items)
        @variance_count = @items.count { |i| i.variance.present? && !i.variance.to_d.zero? }
        @missing_reason_count = @items.count(&:needs_reason?)
        @large_count_items = @stock_take.status == "in_progress" ? @items.select(&:large_count?) : []
        @variance_value_cents = @items.sum { |i| i.variance_value_cents(location_cost: @unit_costs[i.ingredient_id]).to_i }
        @counted_value_cents = @items.sum { |i| i.counted_value_cents(location_cost: @unit_costs[i.ingredient_id]).to_i }
      end

      # Printable blind count sheet for the take that is already open — the same
      # artifact the vendor and category pages produce, scoped to this take's own
      # items so what is written on paper matches what gets typed back in.
      def count_sheet
        authorize_inventory!(:show)
        @show_balance = params[:show_balance] == "1"
        @count_sheet_groups = ::Inventory::CountSheet.new(
          location: @stock_take.location,
          stock_take: @stock_take
        ).call
        @count_sheet_row_count = @count_sheet_groups.sum { |_, rows| rows.size }
      end

      def create
        authorize_inventory!(:create)

        location = Location.find_by(id: params[:location_id])
        if location.blank?
          redirect_to new_admin_inventory_stock_take_path, alert: t("inventory.stock_takes.index.location_required")
          return
        end
        if StockTake.active.where(location: location).exists?
          redirect_to new_admin_inventory_stock_take_path, alert: t("inventory.stock_takes.index.already_in_progress")
          return
        end

        supplier = Supplier.find_by(id: params[:supplier_id]) if params[:supplier_id].present?
        hand_picked = params[:item_scope] == "picked"
        picked_ids = Array(params[:ingredient_ids]).compact_blank.uniq
        if hand_picked && picked_ids.empty?
          redirect_to new_admin_inventory_stock_take_path, alert: t("inventory.stock_takes.index.pick_items_required")
          return
        end
        # A hand-picked item is counted whatever its balance: the user chose it.
        with_stock_only = !hand_picked && params[:with_stock_only] == "1"

        stock_take = StockTake.create!(
          user: current_user,
          location: location,
          supplier: supplier,
          items_hand_picked: hand_picked,
          with_stock_only: with_stock_only,
          status: "in_progress",
          started_at: count_started_at,
          notes: params[:notes]
        )
        items_count = seed_stock_take_items(
          stock_take, location,
          supplier: supplier,
          ingredient_ids: (picked_ids if hand_picked),
          with_stock_only: with_stock_only
        )
        if items_count.zero?
          redirect_to admin_inventory_stock_take_path(stock_take),
            alert: t("inventory.stock_takes.index.no_items_for_filter")
        else
          redirect_to admin_inventory_stock_take_path(stock_take), notice: t("flash.stock_take.started")
        end
      end

      # One item counted on the spot (the "Count now" box on the ingredient usage
      # report): a hand-picked take of one line, expected = the balance right
      # now, applied at once. No approval step, by the owner's choice. The take
      # is kept even when the count matches, so "counted and found right" is
      # history too.
      def quick_count
        authorize_inventory!(:complete)
        back = url_from(params[:return_to]) || new_admin_inventory_stock_take_path

        location = Location.active.find_by(id: params[:location_id])
        ingredient = Ingredient.active.stocked.find_by(id: params[:ingredient_id])
        counted = parse_count(params[:counted_quantity])
        unit = params[:counted_unit].presence || ingredient&.unit
        reason = params[:reason].presence
        error =
          if location.nil? || ingredient.nil? || !ingredient.can_access_location?(location)
            t("inventory.stock_takes.quick_count.not_countable")
          elsif counted.nil?
            t("inventory.stock_takes.quick_count.quantity_required")
          elsif !ingredient.available_units.include?(unit)
            t("inventory.stock_takes.quick_count.unit_invalid")
          elsif reason && !StockTakeItem::REASONS.include?(reason)
            t("inventory.stock_takes.quick_count.reason_required")
          elsif StockTake.active.where(location: location).exists?
            t("inventory.stock_takes.index.already_in_progress")
          end
        return redirect_to(back, alert: error) if error

        # Far above the balance: usually a unit slip. Ask once, keeping what
        # was typed, and save only when the box comes back ticked.
        on_hand_now = IngredientLocation.find_by(ingredient: ingredient, location: location)&.quantity_on_hand
        if params[:confirm_large_count] != "1" &&
           StockTakeItem.large_count?(ingredient.to_base(counted, unit), on_hand_now)
          flash[:quick_count] = params.permit(:counted_quantity, :counted_unit, :note, :reason).to_h.merge(large: true)
          return redirect_to(back, alert: t("inventory.stock_takes.quick_count.large_count",
            counted: fmt_qty(ingredient.to_base(counted, unit)), expected: fmt_qty(on_hand_now.to_d),
            unit: helpers.ingredient_unit_label(ingredient.unit)))
        end

        stock_take = StockTake.transaction do
          take = StockTake.create!(
            user: current_user, location: location, items_hand_picked: true,
            status: "completing", started_at: Time.current
          )
          on_hand = IngredientLocation.find_by(ingredient: ingredient, location: location)&.quantity_on_hand
          item = take.stock_take_items.new(ingredient: ingredient, expected_quantity: on_hand.to_d,
                                           counted_quantity: counted, counted_unit: unit,
                                           reason: reason, note: params[:note].to_s.strip.presence)
          item.calculate_variance!
          item.reason = nil unless item.differs? # a match has nothing to explain
          # A difference needs a reason; nothing is saved without one.
          raise ActiveRecord::Rollback if item.needs_reason?

          item.save!
          take
        end
        unless stock_take
          # Keep what was typed so the manager only has to pick the reason.
          # A large count already confirmed stays confirmed.
          flash[:quick_count] = params.permit(:counted_quantity, :counted_unit, :note).to_h
            .merge(large: params[:confirm_large_count] == "1", large_confirmed: params[:confirm_large_count] == "1")
          return redirect_to(back, alert: t("inventory.stock_takes.quick_count.reason_required"))
        end

        ::Inventory::CompleteStockTakeJob.perform_now(stock_take.id, current_user.id)

        stock_take.reload
        item = stock_take.stock_take_items.first
        if stock_take.status == "completed"
          redirect_to back, notice: t("inventory.stock_takes.quick_count.done",
            name: ingredient.name, expected: fmt_qty(item.expected_quantity), counted: fmt_qty(item.base_counted_quantity),
            difference: fmt_qty(item.variance, signed: true), unit: ingredient.unit)
        else
          redirect_to admin_inventory_stock_take_path(stock_take), alert: t("flash.stock_take.failed_toast", location: location.name)
        end
      end

      def update
        authorize_inventory!(:update)
        unless @stock_take.status == "in_progress"
          redirect_to stock_take_path_with_sort, alert: t("inventory.stock_takes.show.complete_not_allowed")
          return
        end

        params[:stock_take_items]&.each do |id, attrs|
          item = @stock_take.stock_take_items.find(id)
          item.counted_quantity = attrs[:counted_quantity]
          item.counted_unit = attrs[:counted_unit]
          assign_reason(item, attrs)
          item.calculate_variance!
          item.save!
        end
        redirect_to stock_take_path_with_sort, notice: t("flash.stock_take.saved")
      end

      def complete
        authorize_inventory!(:complete)
        unless @stock_take.completable?
          redirect_to stock_take_path_with_sort, alert: t("inventory.stock_takes.show.complete_not_allowed")
          return
        end

        params[:stock_take_items]&.each do |id, attrs|
          item = @stock_take.stock_take_items.find(id)
          item.counted_quantity = attrs[:counted_quantity] if attrs[:counted_quantity].present?
          item.counted_unit = attrs[:counted_unit] if attrs.key?(:counted_unit)
          assign_reason(item, attrs)
          item.calculate_variance!
          item.save!
        end

        # Every difference needs a reason before stock moves. What was typed is
        # already saved above, so the manager only fills in the missing reasons.
        # A failed take is retried as it stands (its rows are read-only), so
        # only an open take is held back.
        missing = @stock_take.status == "in_progress" ? @stock_take.lines_missing_reason : []
        if missing.any?
          redirect_to stock_take_path_with_sort, alert: t("inventory.stock_takes.show.reasons_missing",
            n: missing.size, names: missing.first(5).map { |i| i.ingredient.name }.join("، "))
          return
        end

        # A count many times the system balance is usually a unit slip. Held
        # back until the user ticks that they checked those lines.
        large = @stock_take.status == "in_progress" ? @stock_take.lines_with_large_count : []
        if large.any? && params[:confirm_large_counts] != "1"
          redirect_to stock_take_path_with_sort, alert: t("inventory.stock_takes.show.large_counts",
            n: large.size, names: large.first(5).map { |i| i.ingredient.name }.join("، "))
          return
        end

        @stock_take.update!(status: "completing")
        ::Inventory::CompleteStockTakeJob.perform_later(@stock_take.id, current_user.id)
        redirect_to admin_inventory_stock_takes_path, notice: t("flash.stock_take.completing")
      end

      def cancel
        authorize_inventory!(:complete)
        unless @stock_take.status == "in_progress"
          redirect_to stock_take_path_with_sort, alert: t("inventory.stock_takes.show.cancel_not_allowed")
          return
        end

        # Abandon the count: no variances are applied, so inventory is untouched.
        # The location is freed for a fresh take (the guard only blocks active takes).
        @stock_take.update!(status: "cancelled")
        redirect_to admin_inventory_stock_takes_path, notice: t("flash.stock_take.cancelled")
      end

      private

      def set_stock_take
        @stock_take = StockTake.find(params[:id])
      end

      # Reason + note from a stock-take row. Only a known reason is kept; a
      # blank select clears it.
      def assign_reason(item, attrs)
        if attrs.key?(:reason)
          item.reason = attrs[:reason].presence if attrs[:reason].blank? || StockTakeItem::REASONS.include?(attrs[:reason])
        end
        item.note = attrs[:note].to_s.strip.presence if attrs.key?(:note)
      end

      # A typed count: Arabic-Indic digits allowed, never negative (a shelf
      # cannot hold less than nothing). nil when blank or not a number.
      def parse_count(raw)
        text = raw.to_s.tr("٠١٢٣٤٥٦٧٨٩٫", "0123456789.").strip
        value = BigDecimal(text, exception: false)
        value if value && !value.negative?
      end

      def fmt_qty(value, signed: false)
        text = helpers.number_with_precision(value.to_d, precision: 3, strip_insignificant_zeros: true, delimiter: ",")
        signed && value.to_d.positive? ? "+#{text}" : text
      end

      def stock_take_path_with_sort
        opts = {}
        opts[:sort] = params[:sort] if SORT_COLUMNS.include?(params[:sort].to_s)
        opts[:dir] = params[:dir] if %w[asc desc].include?(params[:dir].to_s)
        opts[:group_by] = params[:group_by] if %w[category vendor].include?(params[:group_by].to_s)
        admin_inventory_stock_take_path(@stock_take, opts)
      end

      def sort_items(items)
        present, blank = partition_for_sort(items)
        sorted_present = present.sort_by { |item| sort_key(item) }
        sorted_present.reverse! if @direction == "desc"
        sorted_present + blank
      end

      # Blank counted / counted_value rows stay at the bottom regardless of direction.
      def partition_for_sort(items)
        case @sort
        when "counted", "counted_value"
          items.partition { |item| item.counted_quantity.present? }
        when "variance", "variance_value"
          items.partition { |item| item.variance.present? }
        else
          [items, []]
        end
      end

      def sort_key(item)
        cost = @unit_costs[item.ingredient_id]
        case @sort
        when "category"
          cat = item.ingredient.ingredient_category
          IngredientCategory.grouping_sort_key(cat) + [item.ingredient.name.to_s.downcase]
        when "counted"
          item.base_counted_quantity.to_d
        when "expected"
          item.expected_quantity.to_d
        when "expected_value"
          item.expected_value_cents(location_cost: cost).to_i
        when "counted_value"
          item.counted_value_cents(location_cost: cost).to_i
        when "unit"
          [helpers.ingredient_unit_label(item.counted_unit.presence || item.ingredient.default_count_unit).to_s, item.ingredient.name.to_s.downcase]
        when "variance"
          item.variance.to_d
        when "variance_value"
          item.variance_value_cents(location_cost: cost).to_i
        else
          item.ingredient.name.to_s.downcase
        end
      end

      # Anchors the count to the user-entered date. A blank or future date falls
      # back to now; a past date keeps the current time-of-day for ordering.
      def count_started_at
        date = begin
          Date.parse(params[:count_date].to_s)
        rescue ArgumentError, TypeError
          nil
        end
        return Time.current if date.nil? || date >= Date.current

        date.to_time.change(hour: Time.current.hour, min: Time.current.min)
      end

      # Seeds one line per active ingredient stocked at +location+, narrowed by:
      # - +supplier+: only ingredients linked to that vendor;
      # - +ingredient_ids+: only the ingredients the user picked by hand;
      # - +with_stock_only+: skip lines whose on-hand is exactly zero. Negative
      #   balances stay in on purpose — they are the ones a count most often fixes.
      #
      # Inventory::CountSheet applies the same rules to printed sheets; keep the
      # two in step so paper and take list the same items.
      def seed_stock_take_items(stock_take, location, supplier: nil, ingredient_ids: nil, with_stock_only: false)
        scope = IngredientLocation.where(location: location).includes(:ingredient)
        scope = scope.where(ingredient_id: supplier.ingredient_ids) if supplier
        scope = scope.where(ingredient_id: ingredient_ids) if ingredient_ids
        scope = scope.where.not(quantity_on_hand: 0) if with_stock_only

        count = 0
        scope.find_each do |il|
          next unless il.ingredient.active? && il.ingredient.stocked?
          # An ingredient scoped away from this location (all_locations off,
          # this location not in its list) has nothing to count here.
          next unless il.ingredient.can_access_location?(location)

          stock_take.stock_take_items.create!(
            ingredient: il.ingredient,
            expected_quantity: il.quantity_on_hand
          )
          count += 1
        end
        count
      end

      # Options for the "choose items" picker: every active ingredient stocked at
      # one of the offered locations, tagged with where it can be counted and
      # which vendors supply it, so the form can narrow the list as the location
      # and vendor change without a round trip.
      def picker_ingredients(locations)
        location_ids = locations.map(&:id)
        by_ingredient = IngredientLocation.where(location_id: location_ids)
          .pluck(:ingredient_id, :location_id)
          .group_by(&:first)

        Ingredient.stocked.where(id: by_ingredient.keys, active: true)
          .includes(:supplier_ingredients, :restricted_locations)
          .order(:name)
          .filter_map do |ingredient|
            allowed = by_ingredient[ingredient.id].map(&:last).select { |id| ingredient.can_access_location?(id) }
            next if allowed.empty?

            {
              value: ingredient.id,
              label: ingredient.name,
              locations: allowed,
              suppliers: ingredient.supplier_ingredients.map(&:supplier_id).uniq
            }
          end
      end

      def record_for_policy
        @stock_take
      end
    end
  end
end
