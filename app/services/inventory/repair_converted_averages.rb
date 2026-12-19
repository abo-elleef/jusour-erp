# frozen_string_literal: true

module Inventory
  # Repairs running averages left in the OLD main unit by a unit change.
  #
  # Until 2026-12-20 RebaseIngredient converted every stored cost except
  # ingredients.average_cost_cents. A sauce moved from kilo to gram kept its
  # per-kilo average; the next manufacturing run blended it with a per-gram
  # batch and wrote 122.70 per gram into the cost recipes read.
  #
  # Each ingredient whose main unit was changed is one of:
  #   stale    nothing has moved the average since the change: divide it by the
  #            change's factor, exactly what the change should have done
  #   blended  a receipt or run has already mixed the two units: the original
  #            average is lost, so start over from the stock on hand (else the
  #            last invoice), like RunningAverageCost.seed
  #   check    looks off but nothing here says what it should be; never written
  #
  # #rows only reads. #apply! writes the stale and blended rows of #rows.
  # Run for one company at a time (Current.company).
  class RepairConvertedAverages
    # A blended average this many times its stock's own price is the unit
    # mistake; anything closer is ordinary price movement.
    FAR = 1.5

    Row = Struct.new(:ingredient, :kind, :average_cents, :cost_cents, :new_cents, :source, keyword_init: true) do
      def fixable? = kind != :check
      # The cost recipes read is wrong today, not only at the next receipt.
      def cost_wrong? = cost_cents.positive? && new_cents.present? && cost_cents > new_cents * FAR
    end

    # A manufacturing run that used a wrong-cost input, so its batch may be
    # priced wrong too.
    Run = Struct.new(:run, :output, :batch_cents, :expected_cents, keyword_init: true)

    def rows
      @rows ||= ingredients.filter_map { |ingredient| row_for(ingredient) }
    end

    # Returns the rows written. An ingredient whose average moved after #rows
    # was read is left alone (run it again).
    def apply!
      ActiveRecord::Base.transaction do
        rows.select(&:fixable?).select { |row| write(row) }
      end
    end

    # Runs since the unit change that used an ingredient whose cost is wrong,
    # where the output batch costs far more than the repaired prices give.
    def suspect_runs
      wrong = rows.select { |r| r.fixable? && r.cost_wrong? }.index_by { |r| r.ingredient.id }
      return [] if wrong.empty?

      template_ids = ManufacturingTemplateLine.where(ingredient_id: wrong.keys).select(:manufacturing_template_id)
      since = wrong.keys.map { |id| changes.fetch(id).map(&:created_at).min }.min
      ManufacturingRun.where(manufacturing_template_id: template_ids, created_at: since..)
        .includes(manufacturing_template: [:output_ingredient, { manufacturing_template_lines: :ingredient }])
        .order(:created_at).filter_map { |run| suspect_run(run, wrong) }
    end

    private

    # { ingredient_id => [main_unit_changed audits, oldest first] }
    def changes
      @changes ||= Audited::Audit
        .where(auditable_type: "Ingredient", action: "main_unit_changed", auditable_id: Ingredient.select(:id))
        .order(:created_at).group_by(&:auditable_id)
    end

    def ingredients
      @ingredients ||= Ingredient.where(id: changes.keys).where("average_cost_cents > 0").order(:name).to_a
    end

    def seeds
      @seeds ||= RunningAverageCost.seed(ingredients: ingredients, dry_run: true).index_by { |s| s.ingredient.id }
    end

    def row_for(ingredient)
      average = UnitCost.of(ingredient.average_cost_cents)
      cost = UnitCost.of(ingredient.cost_per_unit_cents)
      seed = seeds.fetch(ingredient.id)
      shelf = seed.average_cents if seed.source != "kept" && seed.average_cents&.positive?

      factor = factor_since_average(ingredient)
      kind, new_cents, source =
        if factor > 1
          # The cost was converted, so it shows whether the average was: off by
          # about the factor when it was not, about equal when it was.
          reference = cost.positive? ? cost : shelf
          return check(ingredient, average, cost) if reference.nil?
          return if average < reference * Math.sqrt(factor).to_d

          [:stale, UnitCost.round(average / factor), "factor"]
        else
          return check(ingredient, average, cost) if shelf.nil? && cost.positive? && average > cost * FAR
          return if shelf.nil? || average <= shelf * FAR

          [:blended, shelf, seed.source]
        end

      Row.new(ingredient: ingredient, kind: kind, average_cents: average, cost_cents: cost,
              new_cents: new_cents, source: source)
    end

    def check(ingredient, average, cost)
      Row.new(ingredient: ingredient, kind: :check, average_cents: average, cost_cents: cost)
    end

    # The product of the unit changes made after the average last moved.
    def factor_since_average(ingredient)
      changes.fetch(ingredient.id)
        .select { |a| ingredient.average_cost_at.nil? || a.created_at > ingredient.average_cost_at }
        .reduce(1.to_d) { |product, a| product * a.audited_changes.fetch("per_old_unit").to_d }
    end

    def write(row)
      ingredient = Ingredient.lock.find(row.ingredient.id)
      return false unless UnitCost.of(ingredient.average_cost_cents) == row.average_cents

      ingredient.update_columns(average_cost_cents: row.new_cents, average_cost_at: Time.current)
      # Saved, not update_columns, so a corrected cost shows in the history.
      if ingredient.company.ingredient_cost_from_average? && apart?(ingredient.cost_per_unit_cents, row.new_cents)
        ingredient.cost_per_unit_cents = row.new_cents
        ingredient.save!(validate: false)
      end
      true
    end

    # More than rounding: both were kept to 10 decimals separately.
    def apart?(one, other)
      (one.to_d - other.to_d).abs > other.to_d.abs * BigDecimal("0.0001")
    end

    def suspect_run(run, wrong)
      template = run.manufacturing_template
      batch = StockBatch.find_by(ingredient_id: template.output_ingredient_id, batch_reference: run.run_number)
      yield_quantity = template.base_yield_quantity.to_d
      return if batch.nil? || !yield_quantity.positive?

      input_cost = template.manufacturing_template_lines.sum do |line|
        line.base_quantity_used.to_d * (wrong[line.ingredient_id]&.new_cents || line.ingredient.cost_per_unit_cents).to_d
      end
      expected = UnitCost.round(input_cost / yield_quantity)
      return unless batch.cost_per_unit_cents.to_d > expected * FAR

      Run.new(run: run, output: template.output_ingredient, batch_cents: batch.cost_per_unit_cents.to_d,
              expected_cents: expected)
    end
  end
end
