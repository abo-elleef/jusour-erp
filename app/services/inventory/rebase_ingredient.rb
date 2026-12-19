# frozen_string_literal: true

module Inventory
  # Moves an ingredient onto a new (smaller) main unit and converts everything
  # stored in the old one, in one transaction:
  #
  #   RebaseIngredient.call(ingredient: bread, new_unit: piece, per_old_unit: 12)
  #   # 1 كيس (old main) = 12 قطعة (new main)
  #
  # 1. Freeze meaning: rows that carry a typed quantity with a blank unit (blank
  #    means "main unit") get the old main unit written in, so an invoice line
  #    of "3" still reads 3 bags.
  # 2. Amounts stored in the main unit — stock, movements, batches, transfer
  #    quantities, stock-take expected/variance — are multiplied by N.
  # 3. Costs per main unit — standard cost, running average, batch, movement
  #    and supplier prices — are divided by N (kept to 10 decimals; see UnitCost).
  # 4. Units: every other unit's factor is multiplied by N, the old main unit
  #    becomes "1 old = N new", and the new main unit's alternate row goes.
  #    A blank count unit becomes the old main unit, so counting stays in it.
  # 5. Recipe-type lines (item, option and matrix recipes, manufacturing
  #    inputs and yields) are rewritten into the new main unit, snapped to a
  #    whole number when within 0.5% (0.0833 كيس → 1 قطعة).
  # 6. The ingredient's history records the change.
  # 7. Checks before commit: stock value per location unchanged (within a cent
  #    per batch), the ledger-vs-balance gap only scaled, every factor >= 1.
  #    Any failure raises and nothing is saved.
  class RebaseIngredient
    class Error < StandardError; end

    SNAP_TOLERANCE = BigDecimal("0.005")

    # Typed quantities whose unit column may be blank (= main unit).
    FREEZE_UNITS = [
      ["vendor_invoice_lines", "unit_id", "ingredient_id"],
      ["vendor_credit_note_lines", "unit_id", "ingredient_id"],
      ["customer_invoice_lines", "unit_id", "ingredient_id"],
      ["credit_note_lines", "unit_id", "ingredient_id"],
      ["stock_transfer_lines", "unit_id", "ingredient_id"],
      ["stock_transfer_template_lines", "unit_id", "ingredient_id"],
      ["stock_take_items", "counted_unit_id", "ingredient_id"]
    ].freeze

    # Columns holding an amount in the ingredient's main unit.
    SCALE_QUANTITIES = {
      "ingredients" => [%w[quantity_on_hand reorder_threshold max_quantity], "id"],
      "ingredient_locations" => [%w[quantity_on_hand reorder_threshold max_quantity], "ingredient_id"],
      "stock_adjustments" => [%w[quantity_delta balance_after], "ingredient_id"],
      "stock_batches" => [%w[quantity_received quantity_remaining deficit_covered], "ingredient_id"],
      "stock_take_items" => [%w[expected_quantity variance], "ingredient_id"],
      "stock_transfer_lines" => [%w[quantity_requested quantity_sent quantity_received], "ingredient_id"]
    }.freeze

    # Columns holding the cost (cents) of one main unit.
    SCALE_COSTS = {
      "ingredients" => [%w[cost_per_unit_cents average_cost_cents], "id"],
      "stock_batches" => [%w[cost_per_unit_cents provisional_cost_per_unit_cents], "ingredient_id"],
      "stock_adjustments" => [%w[unit_cost_cents], "ingredient_id"],
      "supplier_ingredients" => [%w[price_cents], "ingredient_id"],
      "supplier_price_histories" => [%w[price_cents], "ingredient_id"]
    }.freeze

    Result = Data.define(:ingredient, :old_unit, :new_unit, :per_old_unit, :snaps)
    # What a conversion would do, without saving anything (the units setup page).
    Preview = Data.define(:factors, :line_changes, :error) do
      def ok? = error.nil?
      def snaps = line_changes.select { |c| c[:to] != c[:exact] }
    end

    def self.call(...) = new(...).call

    # Ingredients (of ids) that a POS sale can deduct: those on an item,
    # modifier or combo recipe (Inventory::DeductStockService). Only these
    # are unsafe to convert while a cash drawer is open; manufacturing lines
    # never run at the register.
    def self.sold_ingredient_ids(ids)
      ids = Array(ids).compact
      return Set.new if ids.empty?

      Set.new(Recipe.unscoped.where(ingredient_id: ids).distinct.pluck(:ingredient_id) +
        ModifierRecipe.unscoped.where(ingredient_id: ids).distinct.pluck(:ingredient_id) +
        CombinationRecipeLine.unscoped.where(ingredient_id: ids).distinct.pluck(:ingredient_id))
    end

    # Recipe-type lines that #preview converts: [kind, model, ingredient
    # column, quantity column, unit column]; #call rewrites the same tables.
    RECIPE_LINES = [
      ["recipe", "Recipe", :ingredient_id, :quantity_used, :unit_id],
      ["modifier_recipe", "ModifierRecipe", :ingredient_id, :quantity, :unit_id],
      ["combination_recipe_line", "CombinationRecipeLine", :ingredient_id, :quantity, :unit_id],
      ["manufacturing_input", "ManufacturingTemplateLine", :ingredient_id, :quantity_used, :unit_id],
      ["manufacturing_yield", "ManufacturingTemplate", :output_ingredient_id, :yield_quantity, :yield_unit_id]
    ].freeze

    # { ingredient_id => [[kind, id, quantity, unit_id], ...] } for many
    # ingredients in one query per table (plucked, not loaded as records), so
    # a page previewing every ingredient does not query per row.
    def self.recipe_lines_by_ingredient(ids)
      ids = Array(ids).compact.uniq
      return {} if ids.empty?

      RECIPE_LINES.each_with_object({}) do |(kind, model, key, qty, unit), lines|
        model.constantize.unscoped.where(key => ids).pluck(key, :id, qty, unit).each do |ingredient_id, id, quantity, unit_id|
          (lines[ingredient_id] ||= []) << [kind, id, quantity, unit_id]
        end
      end
    end

    # per_old_unit: how many of the new main unit one old main unit holds.
    def initialize(ingredient:, new_unit:, per_old_unit:, user: nil)
      @ingredient_record = ingredient
      @ingredient_id = ingredient.id
      @new_unit = new_unit
      @n = BigDecimal(per_old_unit.to_s)
      @user = user
      @snaps = []
    end

    def call
      ActiveRecord::Base.transaction do
        @ingredient = Ingredient.unscoped.lock.find(@ingredient_id)
        validate!
        refuse_if_sold_while_drawers_open!
        IngredientLocation.where(ingredient_id: @ingredient.id).lock.to_a

        @old_unit_id = @ingredient.unit_id
        @old_unit_name = @ingredient.unit
        @factors = new_factors
        before = snapshot

        freeze_units
        rewrite_recipe_lines
        scale_amounts
        @ingredient.update_columns(unit_id: @new_unit.id, count_unit_id: new_count_unit_id, updated_at: Time.current)
        rewrite_unit_rows

        verify!(before, snapshot)
        audit!
      end

      Result.new(ingredient: @ingredient.reload, old_unit: @old_unit_name, new_unit: @new_unit.name,
        per_old_unit: @n, snaps: @snaps)
    end

    # Same checks and arithmetic as #call, read-only.
    #
    # lines: this ingredient's entry from .recipe_lines_by_ingredient, when
    # previewing many at once. The ingredient passed to new is then used as
    # loaded (preload its ingredient_units: :unit_ref) instead of re-read.
    def preview(lines: nil)
      @ingredient = if lines then @ingredient_record
                    else Ingredient.unscoped.includes(ingredient_units: :unit_ref).find(@ingredient_id)
                    end
      @old_unit_id = @ingredient.unit_id
      validate!
      @factors = new_factors(@ingredient.ingredient_units.to_a)
      lines ||= self.class.recipe_lines_by_ingredient([@ingredient.id]).fetch(@ingredient.id, [])
      changes = lines.map do |kind, id, quantity, unit_id|
        old_qty = quantity.to_d
        exact = old_qty * factor_for(unit_id)
        { kind: kind, id: id, from: old_qty, from_unit_id: unit_id, to: snap(exact), exact: exact }
      end
      Preview.new(factors: @factors, line_changes: changes, error: nil)
    rescue Error => e
      Preview.new(factors: {}, line_changes: [], error: e.message)
    end

    # Whole number when within 0.5% of one (a rate saved as 0.0833 meant 1/12);
    # otherwise kept to 4 decimals.
    def self.snap(value)
      value = value.to_d
      whole = value.round
      return whole.to_d if whole >= 1 && ((value - whole).abs / whole) <= SNAP_TOLERANCE

      value.round(4)
    end

    private

    attr_reader :n

    def recipe_scopes
      RECIPE_LINES.map do |kind, model, key, qty, unit|
        [kind, model.constantize.unscoped.where(key => @ingredient.id), qty, unit]
      end
    end

    def validate!
      raise Error, I18n.t("inventory.rebase.errors.same_unit") if @new_unit.id == @ingredient.unit_id
      raise Error, I18n.t("inventory.rebase.errors.wrong_company") if @new_unit.company_id != @ingredient.company_id
      raise Error, I18n.t("inventory.rebase.errors.factor_too_small") if n < 1
    end

    # Checked again here, not only on the page: a drawer may open between
    # the click and the background job.
    def refuse_if_sold_while_drawers_open!
      return unless CashDrawerSession.open.exists?
      return unless self.class.sold_ingredient_ids([@ingredient.id]).any?

      raise Error, I18n.t("inventory.rebase.errors.drawers_open", ingredients: @ingredient.name)
    end

    # ---- factors -----------------------------------------------------------

    # unit_id => "1 of this = N new main units", for every unit the ingredient
    # will have, plus the new main unit at 1.
    #
    # rows: the ingredient's unit rows; #preview passes the loaded ones.
    def new_factors(rows = IngredientUnit.unscoped.where(ingredient_id: @ingredient.id).to_a)
      factors = { @new_unit.id => 1.to_d, @old_unit_id => n }
      rows.each do |row|
        next if row.unit_id == @new_unit.id

        factors[row.unit_id] = snap(row.base_units_per_unit.to_d * n)
      end
      small = factors.select { |_id, f| f < 1 }
      if small.any?
        # Only unit rows can fall below 1 (the new main is 1, the old is n >= 1).
        names = rows.select { |row| small.key?(row.unit_id) }.filter_map { |row| row.unit_ref&.name }.join(", ")
        raise Error, I18n.t("inventory.rebase.errors.unit_smaller_than_new_main", units: names)
      end
      factors
    end

    # Factor for a line's unit; a blank or unknown unit reads as the old main
    # unit, as the models do today (Recipe#base_quantity_used rescue).
    def factor_for(unit_id)
      @factors.fetch(unit_id) { n }
    end

    def snap(value) = self.class.snap(value)

    # ---- 1. freeze ---------------------------------------------------------

    def freeze_units
      FREEZE_UNITS.each do |table, column, key|
        update_sql("UPDATE #{table} SET #{column} = :old WHERE #{key} = :id AND #{column} IS NULL", old: @old_unit_id)
      end
      # A production run's typed main-input quantity belongs to its template's
      # main ingredient.
      update_sql(<<~SQL, old: @old_unit_id)
        UPDATE manufacturing_runs SET main_input_unit_id = :old
        WHERE main_input_unit_id IS NULL AND main_input_quantity IS NOT NULL
          AND manufacturing_template_id IN (SELECT id FROM manufacturing_templates WHERE main_ingredient_id = :id)
      SQL
    end

    # ---- 5. recipe-type lines ----------------------------------------------

    def rewrite_recipe_lines
      recipe_scopes.each { |kind, scope, qty_column, unit_column| rewrite_lines(scope, qty_column, unit_column, kind) }
    end

    def rewrite_lines(scope, qty_column, unit_column, kind)
      scope.find_each do |row|
        old_qty = row[qty_column].to_d
        exact = old_qty * factor_for(row[unit_column])
        new_qty = snap(exact)
        @snaps << { kind: kind, id: row.id, from: old_qty, from_unit_id: row[unit_column], to: new_qty, exact: exact } if new_qty != exact
        row.update_columns(qty_column => new_qty, unit_column => @new_unit.id)
      end
    end

    # ---- 2 + 3. amounts and costs ------------------------------------------

    def scale_amounts
      SCALE_QUANTITIES.each do |table, (columns, key)|
        sets = columns.map { |c| "#{c} = #{c} * :n" }.join(", ")
        update_sql("UPDATE #{table} SET #{sets} WHERE #{key} = :id", n: n)
      end
      update_sql(<<~SQL, n: n)
        UPDATE stock_transfer_shipment_lines SET quantity_sent = quantity_sent * :n,
               quantity_received = quantity_received * :n
        WHERE stock_transfer_line_id IN (SELECT id FROM stock_transfer_lines WHERE ingredient_id = :id)
      SQL
      SCALE_COSTS.each do |table, (columns, key)|
        sets = columns.map { |c| "#{c} = ROUND(#{c} / :n, #{UnitCost::SCALE})" }.join(", ")
        update_sql("UPDATE #{table} SET #{sets} WHERE #{key} = :id", n: n)
      end
    end

    # People keep counting in what they counted in before: a blank count unit
    # meant the old main unit, so it is written in (user's rule, 2026-11-27).
    # A count unit that becomes the main unit goes blank, which now means it.
    def new_count_unit_id
      case @ingredient.count_unit_id
      when nil then @old_unit_id
      when @new_unit.id then nil
      else @ingredient.count_unit_id
      end
    end

    # ---- 4. unit rows ------------------------------------------------------

    # Runs after the ingredient points at the new main unit. The old main unit
    # becomes the purchase unit when no other unit is flagged: it is what the
    # ingredient was bought in until now.
    def rewrite_unit_rows
      rows = IngredientUnit.unscoped.where(ingredient_id: @ingredient.id).to_a
      new_main_row = rows.find { |r| r.unit_id == @new_unit.id }
      others = rows - [new_main_row]
      new_main_row&.delete

      others.each do |row|
        row.update_columns(base_units_per_unit: @factors.fetch(row.unit_id), updated_at: Time.current)
      end
      IngredientUnit.unscoped.create!(
        ingredient_id: @ingredient.id, company_id: @ingredient.company_id, unit_id: @old_unit_id,
        base_units_per_unit: n, purchase_unit: others.none?(&:purchase_unit?)
      )
    end

    # ---- 6. audit ----------------------------------------------------------

    def audit!
      Audited::Audit.create!(
        auditable: @ingredient,
        associated: @ingredient.company,
        user: @user || Audited.store[:current_user],
        action: "main_unit_changed",
        audited_changes: { "from" => @old_unit_name, "to" => @new_unit.name, "per_old_unit" => n.to_s("F") },
        version: (@ingredient.audits.maximum(:version) || 0) + 1
      )
    end

    # ---- 7. checks ---------------------------------------------------------

    def snapshot
      batches = StockBatch.unscoped.where(ingredient_id: @ingredient.id)
      {
        value_by_location: batches.group(:location_id)
          .sum(Arel.sql("quantity_remaining * cost_per_unit_cents")).transform_values(&:to_d),
        batch_count: batches.count,
        gap_by_location: ledger_gap_by_location,
        factors: IngredientUnit.unscoped.where(ingredient_id: @ingredient.id).pluck(:base_units_per_unit)
      }
    end

    def ledger_gap_by_location
      sums = StockAdjustment.where(ingredient_id: @ingredient.id).group(:location_id).sum(:quantity_delta)
      balances = IngredientLocation.where(ingredient_id: @ingredient.id).pluck(:location_id, :quantity_on_hand).to_h
      (sums.keys | balances.keys).compact.to_h { |loc| [loc, balances[loc].to_d - sums[loc].to_d] }
    end

    def verify!(before, after)
      tolerance = [before[:batch_count], 1].max
      before[:value_by_location].each do |loc, value|
        next if (after[:value_by_location][loc].to_d - value).abs <= tolerance

        raise Error, I18n.t("inventory.rebase.errors.value_changed", ingredient: @ingredient.name)
      end
      before[:gap_by_location].each do |loc, gap|
        next if (after[:gap_by_location][loc].to_d - (gap * n)).abs <= BigDecimal("0.01")

        raise Error, I18n.t("inventory.rebase.errors.ledger_changed", ingredient: @ingredient.name)
      end
      return unless after[:factors].any? { |f| f.to_d < 1 }

      raise Error, I18n.t("inventory.rebase.errors.unit_smaller_than_new_main", units: "")
    end

    def update_sql(sql, binds = {})
      ActiveRecord::Base.connection.exec_update(
        ActiveRecord::Base.sanitize_sql_array([sql, binds.merge(id: @ingredient.id)])
      )
    end
  end
end
