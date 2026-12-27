# frozen_string_literal: true

module Inventory
  class RunManufacturingService
    class Error < StandardError; end

    def initialize(template:, user:, location:, shelf_life_days:, runs_count: nil,
                   main_input_quantity: nil, main_input_unit: nil, occurred_on: Date.current, notes: nil, automatic: false)
      @template = template
      @user = user
      @location = location
      @shelf_life_days = shelf_life_days.to_i
      @main_input_quantity = main_input_quantity.presence && main_input_quantity.to_d
      @main_input_unit = main_input_unit.presence
      # In main-ingredient mode the run count is derived from the entered amount;
      # otherwise it's whatever the operator typed.
      @runs_count = @template.main_ingredient_controlled? ? derived_runs_count : runs_count.to_d
      @occurred_on = occurred_on
      @notes = notes
      # Recorded by Inventory::AutomaticManufacturingService, not by a person.
      @automatic = automatic
    end

    def call
      validate!

      run = nil
      affected_ingredient_ids = []
      # On-hand before the run, so only an input the run takes below its
      # reorder level alerts (Inventory::LowStockAlert).
      input_ids = @template.manufacturing_template_lines.map(&:ingredient_id)
      previous_on_hand = Ingredient.where(id: input_ids).pluck(:id, :quantity_on_hand).to_h

      ActiveRecord::Base.transaction do
        run = ManufacturingRun.create!(
          manufacturing_template: @template,
          user: @user,
          location: @location,
          runs_count: @runs_count,
          main_input_quantity: @main_input_quantity,
          main_input_unit: @main_input_unit,
          occurred_on: @occurred_on,
          shelf_life_days: @shelf_life_days,
          notes: @notes,
          automatic: @automatic
        )

        total_input_cost_cents = 0

        @template.manufacturing_template_lines.includes(:ingredient).each do |line|
          # Rounded once, as stock is stored (3 decimals): the batches and the
          # movement would otherwise round apart. A part-run can use so little
          # of an input that nothing is left to take.
          quantity = (line.base_quantity_used * @runs_count).round(3)
          next if quantity.zero?

          total_input_cost_cents += (quantity * line.ingredient.cost_per_unit_cents).round
          deduct_input!(line.ingredient, quantity, run)
          affected_ingredient_ids << line.ingredient_id
        end

        output_quantity = @template.base_yield_quantity * @runs_count
        add_output!(output_quantity, total_input_cost_cents, run)
        affected_ingredient_ids << @template.output_ingredient_id
      end

      affected_ingredient_ids.uniq.each do |ingredient_id|
        Inventory::LowStockAlert.after_drop(Ingredient.find(ingredient_id), previous_on_hand[ingredient_id])
      end

      # The new batch shifts the output's weighted average cost. Only the output
      # moves — inputs were drawn down at costs they already carried. Under a
      # bulk run this enqueues inside the outer transaction, so a worker can read
      # ahead of the commit; the nightly inventory:sync_manufactured_costs task
      # corrects anything that lands early.
      Inventory::SyncManufacturedCostJob.perform_later(@template.output_ingredient_id)

      run
    end

    private

    # runs_count implied by the entered main-ingredient amount and the recipe
    # ratio: received_main ÷ main_per_batch (both in the ingredient's base unit).
    def derived_runs_count
      line = @template.main_line
      return 0.to_d if line.nil? || @main_input_quantity.nil?

      per_run_base = line.base_quantity_used
      return 0.to_d unless per_run_base&.positive?

      main_base = @template.main_ingredient.to_base(@main_input_quantity, @main_input_unit)
      main_base / per_run_base
    rescue ArgumentError
      0.to_d
    end

    def validate!
      if @template.main_ingredient_controlled?
        raise Error, I18n.t("production.main_not_configured") if @template.main_line.nil?
        raise Error, I18n.t("production.invalid_main_quantity") if @main_input_quantity.nil? || @main_input_quantity <= 0
      end
      raise Error, I18n.t("production.invalid_runs") unless @runs_count.positive?
      raise Error, I18n.t("production.invalid_shelf_life") unless @shelf_life_days.positive?
      raise Error, I18n.t("production.no_input_lines") if @template.manufacturing_template_lines.empty?
      raise Error, I18n.t("production.location_required") if @location.blank?
      return if @automatic || @template.recorded_by_hand_at?(@location)

      raise Error, I18n.t("production.not_by_hand.#{@template.mode_at(@location)}",
        template: @template.name, location: @location.name)
    end

    # Consume the input from this location's FIFO batches, and record the
    # consumption against the location so its on-hand drops too.
    def deduct_input!(ingredient, quantity, run)
      # Read before the draw-down below moves the average it is taken from.
      unit_cost_cents = Inventory::LocationUnitCost.call(ingredient: ingredient, location: @location)

      Inventory::BatchLedger.draw(Inventory::BatchLedger.batches_at(ingredient, @location), quantity)

      StockAdjustment.create!(
        ingredient: ingredient,
        user: @user,
        location: @location,
        quantity_delta: -quantity,
        unit_cost_cents: unit_cost_cents,
        adjustment_type: "production_consumption",
        source: run,
        reason_notes: consumption_note(run, ingredient)
      )
    end

    def add_output!(output_quantity, total_input_cost_cents, run)
      output_ingredient = @template.output_ingredient
      cost_per_unit_cents = if output_quantity.positive?
                              Inventory::UnitCost.round(total_input_cost_cents.to_d / output_quantity)
                            else
                              0
                            end
      Inventory::RunningAverageCost.record!(ingredient: output_ingredient, quantity: output_quantity,
                                            value_cents: output_quantity.to_d * cost_per_unit_cents.to_d)

      batch = Inventory::BatchLedger.add(
        ingredient: output_ingredient,
        location: @location,
        quantity: output_quantity,
        cost_per_unit_cents: cost_per_unit_cents,
        received_on: @occurred_on,
        expires_on: @occurred_on + @shelf_life_days.days,
        batch_reference: run.run_number
      )

      StockAdjustment.create!(
        ingredient: output_ingredient,
        user: @user,
        location: @location,
        stock_batch: batch,
        quantity_delta: output_quantity,
        adjustment_type: "production_output",
        source: run,
        reason_notes: output_note(run)
      )
    end

    def consumption_note(run, ingredient)
      I18n.t(
        "inventory.manufacturing.adjustment_consumption",
        template: @template.name,
        ingredient: ingredient.name,
        runs: @runs_count,
        run_id: run.id
      )
    end

    def output_note(run)
      I18n.t(
        "inventory.manufacturing.adjustment_output",
        template: @template.name,
        output: @template.output_ingredient.name,
        runs: @runs_count,
        run_id: run.id
      )
    end
  end
end
